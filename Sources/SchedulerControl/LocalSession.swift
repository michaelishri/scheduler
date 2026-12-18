import Foundation
import SchedulerCore

/// The jobs, run by this copy of Scheduler. It also answers the copies that connect to it, and
/// gives the jobs up when the app asks for them.
@MainActor
public final class LocalSession: SchedulerSession, ControlHost {
    /// What the program around this session does for it. All optional.
    public struct Services {
        public var mcpStatus: @MainActor () -> MCPStatus = { MCPStatus() }
        public var newMCPToken: @MainActor () -> Void = {}
        /// The session is ending: stop anything that reaches the engine from outside.
        public var shutdown: @MainActor () -> Void = {}

        public init() {}
    }

    public let engine: Engine
    public let owner: Participant
    public var isOwner: Bool { true }
    public private(set) var isOver = false
    public var services = Services() {
        // The copies connected to this one are told about MCP from here on, as it changes.
        didSet { server?.noteHostChanged() }
    }
    /// False in tests that reload by hand.
    public var watchesFolder = true

    public var onMoved: (@MainActor (_ old: String, _ new: String) -> Void)?
    public var onJobsChanged: (@MainActor () -> Void)?
    public var onSettingsChanged: (@MainActor () -> Void)?
    /// The jobs were handed to another copy. This session is over; that copy can be joined.
    public var onResigned: (@MainActor () -> Void)?

    private let lock: OwnerLock
    private let controlPath: String
    private var server: ControlServer?

    /// `lock` must be held already: taking it is how a copy finds out that it is the one to run the jobs.
    public init(engine: Engine, lock: OwnerLock, me: Participant, controlPath: String) {
        self.engine = engine
        self.lock = lock
        owner = me
        self.controlPath = controlPath
    }

    /// Loads the jobs, starts timing them, and starts answering other copies.
    public func start() {
        engine.onMoved = { [weak self] old, new in
            self?.server?.noteMoved(old: old, new: new)
            self?.onMoved?(old, new)
        }
        engine.onJobsChanged = { [weak self] in self?.onJobsChanged?() }
        engine.start(watching: watchesFolder)
        let server = ControlServer(engine: engine, path: controlPath, owner: owner, host: self)
        // Without it this copy still runs the jobs; other copies just cannot join it.
        if (try? server.start()) != nil { self.server = server }
    }

    /// The copies connected to this one.
    public var participants: [Participant] { server?.participants ?? [] }

    public var state: ControlState { engine.controlState(mcp: services.mcpStatus()) }
    public var runs: [String: [RunRecord]] { engine.runs.runs }

    @discardableResult
    public func send(_ request: ControlRequest) async throws -> ControlResult {
        guard !isOver else { throw ControlError.disconnected }
        switch request {
        case .settingsChanged:
            // Changed here, so already acted on here: only the other copies need telling.
            server?.noteSettingsChanged()
            return .done
        case .newMCPToken:
            services.newMCPToken()
            return .done
        default:
            return try engine.perform(request)
        }
    }

    /// This copy is quitting: stops the jobs, tells the others, and lets one of them take over.
    public func close() {
        guard !isOver else { return }
        isOver = true
        services.shutdown()
        // The socket goes before the lock, so the next owner's is never the one removed.
        server?.stop(.quitting)
        server = nil
        engine.shutdown()
        lock.release()
    }

    // MARK: ControlHost

    public var mcpStatus: MCPStatus { services.mcpStatus() }

    public func settingsChanged() { onSettingsChanged?() }

    public func newMCPToken() { services.newMCPToken() }

    public var allowsHandover: Bool { true }

    public func resign() {
        isOver = true
        services.shutdown()
        engine.shutdown()
        lock.release()
    }

    public func resigned() {
        server = nil
        onResigned?()
    }
}
