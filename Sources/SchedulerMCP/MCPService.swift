import Darwin
import Foundation
import MCP
import Observation
import SchedulerCore
import System

/// Switches Scheduler's MCP server on and off, and says how it is doing.
///
/// On, it listens in two places: on 127.0.0.1 for clients that speak HTTP (they must send the
/// token), and on a socket of this user's own for the `scheduler-mcp` command.
@MainActor
@Observable
public final class MCPService {
    public enum State: Equatable, Sendable {
        case off
        case starting
        case listening(port: Int)
        /// The `scheduler-mcp` command can connect, but HTTP clients cannot, with why. The port is
        /// tried again every `retryInterval` until it can be had.
        case commandOnly(port: Int, problem: String)
        /// Could not be switched on, with why.
        case failed(String)
    }

    public private(set) var state: State = .off
    /// The token HTTP clients must send. Empty until MCP has been switched on once.
    public private(set) var token = ""
    /// How many clients are connected through the `scheduler-mcp` command right now.
    public private(set) var helperConnections = 0

    @ObservationIgnored private let engine: Engine
    @ObservationIgnored public let access: MCPAccess
    @ObservationIgnored private let version: String

    @ObservationIgnored private var http: HTTPListener?
    @ObservationIgnored private var httpServer: Server?
    @ObservationIgnored private var socket: SocketListener?
    /// The command's connections being served, by their descriptor.
    @ObservationIgnored private var sessions: [Int32: Task<Void, Never>] = [:]
    /// What was last asked for; changes are carried out one after another.
    @ObservationIgnored private var wanted: (enabled: Bool, port: Int) = (false, 0)
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Waits to try the HTTP port again after it could not be had.
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// How long to wait before trying a port that could not be had again.
    @ObservationIgnored public var retryInterval: Duration = .seconds(5)

    public init(engine: Engine, access: MCPAccess, version: String) {
        self.engine = engine
        self.access = access
        self.version = version
        // Shown in Settings even while MCP is off, once there is one.
        token = (try? String(contentsOf: access.tokenURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The address HTTP clients connect to.
    public nonisolated static func endpoint(port: Int) -> String { "http://127.0.0.1:\(port)\(HTTPListener.path)" }

    /// Brings what is listening in line with the settings. Returns at once; `settled()` waits for it.
    public func update(enabled: Bool, port: Int) {
        wanted = (enabled, port)
        enqueue()
    }

    private func enqueue(restart: Bool = false) {
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            await self?.reconcile(restart: restart)
        }
    }

    /// Waits until every change asked for so far has been carried out.
    public func settled() async {
        await work?.value
    }

    /// Makes a new token and, when on, starts again with it: clients holding the old one are refused.
    public func newToken() {
        do {
            token = try access.newToken()
        } catch {
            state = .failed("A new token could not be saved. \(error.localizedDescription)")
            return
        }
        enqueue(restart: true)
    }

    /// Stops listening at once, without waiting for connections to wind down. For when the app is
    /// about to exit and cannot wait.
    public func shutdownNow() {
        wanted = (false, 0)
        retry?.cancel()
        retry = nil
        socket?.stop()
        socket = nil
        http?.stop()
        http = nil
        for descriptor in sessions.keys { Darwin.shutdown(descriptor, SHUT_RDWR) }
        state = .off
    }

    /// Stops everything, and waits until it has stopped.
    public func shutdown() async {
        wanted = (false, 0)
        await work?.value
        await stop()
        state = .off
    }

    /// The socket for the `scheduler-mcp` command and the HTTP listener are started independently: a
    /// port that cannot be had, for a while or for good, never keeps the command from connecting.
    private func reconcile(restart: Bool = false) async {
        retry?.cancel()
        retry = nil
        let (enabled, port) = wanted
        guard enabled else {
            await stop()
            state = .off
            return
        }
        if !restart, case .listening(let current) = state, current == port || port == 0 { return }

        if socket == nil {
            state = .starting
            do {
                try startSocket()
            } catch {
                await stop()
                state = .failed(error.localizedDescription)
                return
            }
        }

        // A new port or a new token needs a new HTTP listener; the command's connections carry on.
        await stopHTTP()
        do {
            token = try access.token()
            state = .listening(port: try await startHTTP(port: port))
        } catch {
            await stopHTTP()
            state = .commandOnly(port: port, problem: error.localizedDescription)
            retryLater()
        }
    }

    private func startSocket() throws {
        let socket = SocketListener(path: access.socketPath) { [weak self] descriptor in
            Task { @MainActor in
                guard let self, self.socket != nil else {
                    close(descriptor)
                    return
                }
                self.serve(descriptor)
            }
        }
        try socket.start()
        self.socket = socket
    }

    private func startHTTP(port: Int) async throws -> Int {
        let server = await SchedulerTools.makeServer(engine: engine, version: version)
        // The checks every request passes, in order: where it comes from, then the token, then its form.
        let transport = StatelessHTTPServerTransport(validators: [
            OriginValidator.localhost(),
            TokenValidator(token: token),
            AcceptHeaderValidator(mode: .requiresJSON),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        try await server.start(transport: transport)
        httpServer = server
        let listener = HTTPListener(port: port) { request in await transport.handleRequest(request) }
        http = listener
        return try await listener.start()
    }

    /// Tries the port again in a while, unless something else changes first.
    private func retryLater() {
        let interval = retryInterval
        retry = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self, self.wanted.enabled else { return }
            self.enqueue()
        }
    }

    private func stopHTTP() async {
        http?.stop()
        http = nil
        await httpServer?.stop()
        httpServer = nil
    }

    private func stop() async {
        retry?.cancel()
        retry = nil
        socket?.stop()
        socket = nil
        // Ending a connection's reads ends its server, which then tidies up after itself.
        for descriptor in sessions.keys { Darwin.shutdown(descriptor, SHUT_RDWR) }
        for task in sessions.values { await task.value }
        sessions.removeAll()
        await stopHTTP()
    }

    /// Serves one connection from the `scheduler-mcp` command: a server of its own, speaking the
    /// same line-by-line framing as stdio, until the command goes away.
    private func serve(_ descriptor: Int32) {
        helperConnections += 1
        sessions[descriptor] = Task { [weak self, engine, version] in
            let server = await SchedulerTools.makeServer(engine: engine, version: version)
            let end = FileDescriptor(rawValue: descriptor)
            do {
                try await server.start(transport: StdioTransport(input: end, output: end))
                try await server.waitUntilFinished()
            } catch {
                // The command went away, or sent something that is not MCP.
            }
            await server.stop()
            close(descriptor)
            guard let self else { return }
            self.helperConnections -= 1
            self.sessions[descriptor] = nil
        }
    }
}
