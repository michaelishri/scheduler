import Darwin
import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// A throwaway folder with a jobs folder, a support folder and scripts, removed when the test ends.
final class Folder: @unchecked Sendable {
    let url: URL
    let defaultsName: String

    init() {
        // Short, because a socket's path has to fit in about a hundred bytes.
        url = URL(fileURLWithPath: "/private/tmp/sched-tui-\(UUID().uuidString.prefix(8))")
        // A store named by a path keeps its file there, so it goes when the folder does and
        // nothing is left in ~/Library/Preferences.
        defaultsName = url.appendingPathComponent("prefs").path
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var jobs: URL { url.appendingPathComponent("jobs") }
    var support: URL { url.appendingPathComponent("support") }
    var locations: Engine.Locations { .init(jobs: jobs, support: support) }

    func write(_ name: String, _ text: String) {
        let target = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: target, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path) }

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

    /// A terminal copy on this folder: a keeper and the model on top of it, with preferences of its own
    /// instance but the same store, as two real copies have.
    @MainActor
    func makeModel() -> TUIModel {
        let support = support, jobs = jobs, trash = url.appendingPathComponent("trash")
        let path = MCPAccess(support: support).controlSocketPath
        let me = Participant(kind: OwnerLock.terminal, version: "test")
        let keeper = SessionKeeper(lock: OwnerLock(support: support), path: path, me: me) { lock in
            let engine = Engine(locations: .init(jobs: jobs, support: support))
            engine.runner.useLoginShell = false
            engine.runner.killGrace = 1
            engine.jobs.trash = { url in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            }
            let local = LocalSession(engine: engine, lock: lock, me: me, controlPath: path)
            local.watchesFolder = false
            return local
        }
        keeper.retryEvery = .milliseconds(20)
        return TUIModel(keeper: keeper, settings: AppSettings(defaults: UserDefaults(suiteName: defaultsName)!), locations: locations)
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
