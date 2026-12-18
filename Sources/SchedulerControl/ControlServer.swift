import Foundation
import Observation
import SchedulerCore

/// The owner's end of the control socket: tells its clients what the engine is doing, and carries
/// out what they ask.
@MainActor
public final class ControlServer {
    private final class Client {
        let connection: LineConnection
        /// Set once the client has said hello. Events go only to clients that have.
        var participant: Participant?

        init(connection: LineConnection) {
            self.connection = connection
        }
    }

    public let path: String
    private let engine: Engine
    private let owner: Participant
    private weak var host: ControlHost?

    private var listener: SocketListener?
    private var clients: [Int: Client] = [:]
    private var nextClient = 1
    /// What the clients were last told, so that only changes are sent.
    private var sentState: ControlState?
    private var sentRuns: [String: [RunRecord]] = [:]
    private var moves: [Move] = []
    /// Counts up each time watching the engine starts over, so an old watch does nothing.
    private var watch = 0
    /// A client waiting for the jobs to go quiet so it can take them over, and the request to answer.
    private var waiting: (client: Int, request: Int)?

    public init(engine: Engine, path: String, owner: Participant, host: ControlHost?) {
        self.engine = engine
        self.path = path
        self.owner = owner
        self.host = host
    }

    public var isListening: Bool { listener != nil }

    /// The clients connected right now.
    public var participants: [Participant] { clients.values.compactMap(\.participant) }

    public func start() throws {
        guard listener == nil else { return }
        let listener = SocketListener(path: path) { [weak self] descriptor in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.listener != nil else {
                        close(descriptor)
                        return
                    }
                    self.accept(descriptor)
                }
            }
        }
        try listener.start()
        self.listener = listener
        watch += 1
        observe(watch)
    }

    /// What the host reports is now read from somewhere new (its MCP server was set up after this
    /// started): look again, and watch that too. Nothing while not listening.
    public func noteHostChanged() {
        guard listener != nil else { return }
        watch += 1
        refresh()
        observe(watch)
    }

    /// Stops taking new connections. The ones that are open stay open.
    ///
    /// This must happen before the lock is let go: the next owner puts its own socket at the same path.
    public func stopListening() {
        listener?.stop()
        listener = nil
    }

    /// Stops altogether: tells every client why, if there is a why, and ends their connections.
    public func stop(_ leaving: Leaving? = nil) {
        stopListening()
        watch += 1
        if let leaving { broadcast(.leaving(leaving)) }
        waiting = nil
        for client in clients.values { client.connection.finish() }
        clients = [:]
    }

    /// A job's id changed. Clients hear of it together with the jobs as they are afterwards.
    public func noteMoved(old: String, new: String) {
        guard hasAudience else { return }
        moves.append(Move(old: old, new: new))
    }

    /// The owner changed the shared preferences itself.
    public func noteSettingsChanged() {
        broadcast(.settingsChanged)
    }

    // MARK: Connections

    private func accept(_ descriptor: Int32) {
        let id = nextClient
        nextClient += 1
        let connection = LineConnection(
            descriptor: descriptor,
            onLine: { [weak self] line in
                // The main queue keeps one client's requests in the order they were sent.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(line, from: id) } }
            },
            onClose: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.closed(id) } }
            }
        )
        clients[id] = Client(connection: connection)
        connection.start()
    }

    private func closed(_ id: Int) {
        clients[id] = nil
        if waiting?.client == id { waiting = nil }
    }

    private var hasAudience: Bool { clients.values.contains { $0.participant != nil } }

    private func broadcast(_ event: ControlEvent) {
        let line = ControlEnvelope.encode(ControlEnvelope(event: event))
        for client in clients.values where client.participant != nil { client.connection.send(line) }
    }

    private func reply(_ result: ControlResult, to request: Int, of client: Int) {
        clients[client]?.connection.send(ControlEnvelope.encode(ControlEnvelope(id: request, result: result)))
    }

    private func reply(error: String, to request: Int, of client: Int) {
        clients[client]?.connection.send(ControlEnvelope.encode(ControlEnvelope(id: request, error: error)))
    }

    // MARK: Changes

    /// Watches everything clients are told about. Observation reports the next change once, so each
    /// report sends what changed and starts watching again.
    private func observe(_ number: Int) {
        withObservationTracking {
            _ = engine.jobs.entries
            _ = engine.jobs.groups
            _ = engine.runner.running
            _ = engine.groupRuns
            _ = engine.scheduler.nextRuns
            _ = engine.runs.runs
            _ = host?.mcpStatus
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.watch == number else { return }
                    self.refresh()
                    self.observe(number)
                }
            }
        }
    }

    /// Sends whatever differs from what the clients were last told.
    private func refresh() {
        guard hasAudience else {
            // Nobody to tell: whoever joins next is told everything.
            sentState = nil
            sentRuns = [:]
            moves = []
            return
        }
        let state = engine.controlState(mcp: host?.mcpStatus ?? MCPStatus())
        if state != sentState || !moves.isEmpty {
            sentState = state
            broadcast(.state(state, moved: moves))
            moves = []
        }
        let runs = engine.runs.runs
        for job in Set(runs.keys).union(sentRuns.keys) where runs[job] != sentRuns[job] {
            broadcast(.runs(job: job, records: runs[job] ?? []))
        }
        sentRuns = runs
        if waiting != nil, engine.isIdle { grantWaiting() }
    }

    // MARK: Requests

    private func received(_ line: Data, from id: Int) {
        guard let client = clients[id] else { return }
        guard let envelope = ControlEnvelope.decode(line), let request = envelope.request, let number = envelope.id else {
            // Not something this version understands. A reply cannot be addressed, so there is none.
            return
        }
        if case .hello(let participant) = request {
            guard participant.protocolVersion == ControlProtocol.version else {
                reply(error: "This copy of Scheduler and the one running the jobs are different versions. Quit both and start again.", to: number, of: id)
                client.connection.finish()
                return
            }
            // Those already here are brought up to date first, so everyone is told from the same point.
            refresh()
            client.participant = participant
            let state = engine.controlState(mcp: host?.mcpStatus ?? MCPStatus())
            sentState = state
            sentRuns = engine.runs.runs
            reply(.welcome(Welcome(owner: owner, state: state, runs: sentRuns)), to: number, of: id)
            return
        }
        guard client.participant != nil else {
            reply(error: "Say hello first.", to: number, of: id)
            return
        }
        switch request {
        case .settingsChanged:
            host?.settingsChanged()
            let line = ControlEnvelope.encode(ControlEnvelope(event: .settingsChanged))
            for (other, client) in clients where other != id && client.participant != nil { client.connection.send(line) }
            refresh()
            reply(.done, to: number, of: id)
        case .newMCPToken:
            host?.newMCPToken()
            refresh()
            reply(.done, to: number, of: id)
        case .handover(let mode):
            handover(mode, to: id, request: number)
        case .cancelHandover:
            if let waiting, waiting.client == id {
                self.waiting = nil
                reply(.handover(.refused("Cancelled.")), to: waiting.request, of: id)
            }
            reply(.done, to: number, of: id)
        default:
            do {
                let result = try engine.perform(request)
                // The change goes out before the reply, so a client never hears "done" about
                // something it has not been shown yet.
                refresh()
                reply(result, to: number, of: id)
            } catch {
                refresh()
                reply(error: error.localizedDescription, to: number, of: id)
            }
        }
    }

    // MARK: Handing over

    private func handover(_ mode: HandoverMode, to client: Int, request: Int) {
        guard let host, host.allowsHandover else {
            reply(.handover(.refused("The app keeps the jobs while it is open.")), to: request, of: client)
            return
        }
        switch mode {
        case .ifIdle:
            guard engine.isIdle else {
                reply(.handover(.busy(running: max(1, engine.runner.running.count))), to: request, of: client)
                return
            }
        case .whenIdle:
            guard engine.isIdle else {
                if let earlier = waiting { reply(.handover(.refused("Another copy asked after you.")), to: earlier.request, of: earlier.client) }
                waiting = (client, request)
                return
            }
        case .now:
            break
        }
        grant(to: client, requests: [request])
    }

    private func grantWaiting() {
        guard let waiting else { return }
        grant(to: waiting.client, requests: [waiting.request])
    }

    /// Stops being the owner and tells `client` to go ahead.
    private func grant(to client: Int, requests: [Int]) {
        var requests = requests
        if let waiting {
            // The same client's earlier, patient request is answered too; anyone else's is turned down.
            if waiting.client == client {
                requests.append(waiting.request)
            } else {
                reply(.handover(.refused("Another copy took the jobs.")), to: waiting.request, of: waiting.client)
            }
            self.waiting = nil
        }
        watch += 1
        broadcast(.leaving(.handingOver))
        stopListening()
        host?.resign()
        for request in Set(requests) { reply(.handover(.granted), to: request, of: client) }
        for client in clients.values { client.connection.finish() }
        clients = [:]
        host?.resigned()
    }
}
