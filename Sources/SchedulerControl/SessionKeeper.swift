import Foundation
import Observation
import SchedulerCore

/// Keeps a terminal copy of Scheduler in a session, whatever the other copies do.
///
/// - Nothing else has the jobs: this copy takes them (a `LocalSession`).
/// - Another copy has them: this one joins it (a `RemoteSession`).
/// - That copy quits or dies: this one takes the jobs, or joins whichever copy got there first.
/// - The app asks for the jobs while this copy has them: they are handed over, and this copy joins the app.
///
/// The session changes under whatever is showing it; `generation` says when.
@MainActor
@Observable
public final class SessionKeeper {
    public enum Phase: Equatable, Sendable {
        /// Finding out who has the jobs.
        case starting
        /// This copy runs the jobs.
        case owner
        /// Another copy runs them and this one is connected to it.
        case client(of: Participant)
        /// Another copy has the jobs but does not answer. Still trying.
        case unreachable
        /// The copy that has the jobs turned this one away, with why. Still trying, in case it quits.
        case refused(String)
        /// `stop()` was called.
        case stopped
    }

    public private(set) var phase: Phase = .starting
    /// The session to show. When one ends it stays here, showing what it last knew, until the next begins.
    public private(set) var session: (any SchedulerSession)?
    /// Goes up each time `session` becomes a different one.
    public private(set) var generation = 0

    /// Called with each new session, ready to show: its jobs are loaded. The place to set its callbacks.
    @ObservationIgnored public var onSession: (@MainActor (any SchedulerSession) -> Void)?

    /// How long a copy that has the lock may stay silent before `phase` says so.
    @ObservationIgnored public var patience: Duration = .seconds(3)
    /// After the jobs were handed over, how long the copy that asked for them has to turn up
    /// before this one would take them back.
    @ObservationIgnored public var handoverGrace: Duration = .seconds(5)
    @ObservationIgnored public var retryEvery: Duration = .milliseconds(100)

    @ObservationIgnored private let lock: OwnerLock
    @ObservationIgnored private let path: String
    @ObservationIgnored private let me: Participant
    @ObservationIgnored private let makeLocal: @MainActor (OwnerLock) -> LocalSession
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0

    /// `makeLocal` builds a session on a new engine, for the lock it is given (held by then).
    /// It is called each time this copy becomes the one that runs the jobs.
    public init(lock: OwnerLock, path: String, me: Participant, makeLocal: @escaping @MainActor (OwnerLock) -> LocalSession) {
        self.lock = lock
        self.path = path
        self.me = me
        self.makeLocal = makeLocal
    }

    public var local: LocalSession? { session as? LocalSession }
    public var remote: RemoteSession? { session as? RemoteSession }

    public func start() {
        guard task == nil, phase != .stopped else { return }
        establish()
    }

    /// This copy is quitting. If it runs the jobs they stop, and another copy may take them.
    public func stop() {
        phase = .stopped
        attempt += 1
        task?.cancel()
        task = nil
        if let local, !local.isOver { local.close() }
        remote?.close()
    }

    /// Looks for a session. Until `joinOnlyFor` has passed, the lock is left alone: it is another copy's to take.
    private func establish(joinOnlyFor: Duration? = nil) {
        attempt += 1
        let number = attempt
        task?.cancel()
        task = Task { [weak self] in await self?.seek(number, joinOnlyFor: joinOnlyFor) }
    }

    private func seek(_ number: Int, joinOnlyFor: Duration?) async {
        let clock = ContinuousClock()
        let began = clock.now
        while attempt == number, !Task.isCancelled {
            let waited = clock.now - began
            if joinOnlyFor.map({ waited >= $0 }) ?? true, lock.acquire(as: me.kind) {
                let local = makeLocal(lock)
                local.onResigned = { [weak self, weak local] in
                    guard let self, let local, self.session === local, self.phase != .stopped else { return }
                    // The copy that asked needs a moment to take the lock and start listening.
                    self.phase = .starting
                    self.establish(joinOnlyFor: self.handoverGrace)
                }
                // Loaded before it is shown, so whatever was on screen can be found in it again.
                local.start()
                adopt(local, .owner)
                return
            }
            do {
                if let remote = try await RemoteSession.join(path: path, as: me) {
                    guard attempt == number, !Task.isCancelled else {
                        remote.close()
                        return
                    }
                    remote.onEnded = { [weak self, weak remote] why in
                        guard let self, let remote, self.session === remote, self.phase != .stopped else { return }
                        self.phase = .starting
                        // An owner that is handing over has someone in mind; one that quit or died has not.
                        self.establish(joinOnlyFor: why == .handingOver ? self.handoverGrace : nil)
                    }
                    adopt(remote, .client(of: remote.owner))
                    // It may have ended in the moment before anyone was listening for that.
                    if remote.isOver { remote.onEnded?(remote.leaving) }
                    return
                }
            } catch {
                guard attempt == number, !Task.isCancelled else { return }
                phase = .refused(error.localizedDescription)
                // It will not change its mind, but it may quit.
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            guard attempt == number, !Task.isCancelled else { return }
            if case .refused = phase {} else if waited >= patience, phase != .unreachable { phase = .unreachable }
            try? await Task.sleep(for: retryEvery)
        }
    }

    private func adopt(_ new: any SchedulerSession, _ phase: Phase) {
        task = nil
        session = new
        generation += 1
        self.phase = phase
        onSession?(new)
    }
}
