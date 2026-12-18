import Darwin
import Foundation
import SchedulerCore
import Testing
@testable import SchedulerControl

/// A throwaway folder with a jobs folder, a support folder and scripts, removed when the test ends.
final class Folder {
    let url: URL

    init() {
        // Short, because a socket's path has to fit in about a hundred bytes.
        url = URL(fileURLWithPath: "/private/tmp/sched-ctl-\(UUID().uuidString.prefix(8))")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var jobs: URL { url.appendingPathComponent("jobs") }
    var support: URL { url.appendingPathComponent("support") }
    var access: MCPAccess { MCPAccess(support: support) }

    func write(_ name: String, _ text: String) {
        let target = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: target, atomically: true, encoding: .utf8)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }

    /// Writes an executable script and returns its path.
    @discardableResult
    func script(_ name: String, _ body: String) -> String {
        write(name, body)
        let path = url.appendingPathComponent(name).path
        chmod(path, 0o755)
        return path
    }

    /// A job on its own that runs `body`.
    func job(_ id: String, _ body: String = "#!/bin/sh\necho hello\n") {
        let path = script("\(id).sh", body)
        write("jobs/\(id).yaml", "name: \(id)\nrun: \(path)\n")
    }

    /// A session that runs this folder's jobs, not started yet. `lock` must be held.
    @MainActor
    func makeLocal(lock: OwnerLock, kind: String = OwnerLock.terminal) -> LocalSession {
        let local = LocalSession(
            engine: makeEngine(started: false), lock: lock,
            me: Participant(kind: kind, version: "test"), controlPath: access.controlSocketPath
        )
        local.watchesFolder = false
        return local
    }

    /// An engine on this folder. What it deletes goes to the folder's own "trash".
    @MainActor
    func makeEngine(started: Bool = true) -> Engine {
        let engine = Engine(locations: .init(jobs: jobs, support: support))
        engine.runner.useLoginShell = false
        engine.runner.killGrace = 1
        let bin = url.appendingPathComponent("trash")
        engine.jobs.trash = { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        if started { engine.start(watching: false) }
        return engine
    }
}

/// Polls until `condition` holds or the time runs out.
@MainActor
func eventually(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// The program around the engine, as far as the control server needs one.
@MainActor
final class TestHost: ControlHost {
    let engine: Engine
    let lock: OwnerLock
    var mcpStatus = MCPStatus()
    var allowsHandover = true
    var settingsChanges = 0
    var tokens = 0
    var resignations = 0
    /// Whether the server was still taking connections when this was told to let go.
    var wasListeningAtResign: Bool?
    weak var server: ControlServer?

    init(engine: Engine, lock: OwnerLock) {
        self.engine = engine
        self.lock = lock
    }

    func settingsChanged() { settingsChanges += 1 }
    func newMCPToken() { tokens += 1 }

    func resign() {
        wasListeningAtResign = server?.isListening
        engine.shutdown()
        lock.release()
    }

    func resigned() { resignations += 1 }
}

/// An owner: an engine, the lock, and a control server on the folder's socket.
@MainActor
final class Owner {
    let engine: Engine
    let lock: OwnerLock
    let host: TestHost
    let server: ControlServer

    /// `holding` is a lock already taken for this owner, as after a take-over.
    init(_ folder: Folder, kind: String = OwnerLock.terminal, holding: OwnerLock? = nil) throws {
        lock = holding ?? OwnerLock(support: folder.support)
        #expect(lock.acquire(as: kind))
        engine = folder.makeEngine()
        host = TestHost(engine: engine, lock: lock)
        server = ControlServer(
            engine: engine, path: folder.access.controlSocketPath,
            owner: Participant(kind: kind, version: "test"), host: host
        )
        host.server = server
        engine.onMoved = { [server] old, new in server.noteMoved(old: old, new: new) }
        try server.start()
    }

    func stop() {
        server.stop()
        engine.shutdown()
        lock.release()
    }
}

/// A client that keeps what the owner tells it.
@MainActor
final class Mirror {
    var client: ControlClient!
    var welcome: Welcome?
    var state: ControlState?
    var runs: [String: [RunRecord]] = [:]
    var moves: [Move] = []
    var events: [ControlEvent] = []
    var leaving: Leaving?
    var settingsChanges = 0
    var closed = false

    init?(_ folder: Folder) {
        guard let client = ControlClient(
            path: folder.access.controlSocketPath,
            onEvent: { [weak self] event in self?.apply(event) },
            onClose: { [weak self] in self?.closed = true }
        ) else { return nil }
        self.client = client
    }

    private func apply(_ event: ControlEvent) {
        events.append(event)
        switch event {
        case .state(let state, let moved):
            self.state = state
            moves += moved
        case .runs(let job, let records):
            runs[job] = records.isEmpty ? nil : records
        case .settingsChanged:
            settingsChanges += 1
        case .leaving(let why):
            leaving = why
        }
    }

    /// Says hello and keeps what comes back.
    @discardableResult
    func join(kind: String = OwnerLock.terminal, protocolVersion: Int = ControlProtocol.version) async throws -> Welcome {
        let result = try await client.send(.hello(Participant(kind: kind, version: "test", protocolVersion: protocolVersion)))
        guard case .welcome(let welcome) = result else { throw ControlError("No welcome: \(result)") }
        self.welcome = welcome
        state = welcome.state
        runs = welcome.runs
        return welcome
    }
}
