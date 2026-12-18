import Foundation
import SchedulerCore

/// The jobs as a screen sees them, whoever runs them.
///
/// A copy of Scheduler that runs the jobs itself has a `LocalSession`; one that is connected to
/// another copy has a `RemoteSession`. Both show the same things and take the same requests, so
/// the screens above them do not need to know which they have. What a session shows can be watched
/// with Observation.
@MainActor
public protocol SchedulerSession: AnyObject {
    /// The copy of Scheduler that runs the jobs: this one, or the one this is connected to.
    var owner: Participant { get }
    /// True when this copy runs the jobs.
    var isOwner: Bool { get }
    /// True once this session has ended: the jobs were handed over, or the owner went away.
    /// It still shows what it last knew, but takes no more requests.
    var isOver: Bool { get }

    var state: ControlState { get }
    /// Runs by job id, newest first.
    var runs: [String: [RunRecord]] { get }

    /// Asks for something to be done. Throws, in words that can be shown, when it cannot be.
    @discardableResult
    func send(_ request: ControlRequest) async throws -> ControlResult

    /// A job was given another id, by being moved into or out of a group. Called before `onJobsChanged`.
    var onMoved: (@MainActor (_ old: String, _ new: String) -> Void)? { get set }
    /// The jobs or groups changed.
    var onJobsChanged: (@MainActor () -> Void)? { get set }
    /// Another copy changed the preferences all copies share: read them again.
    var onSettingsChanged: (@MainActor () -> Void)? { get set }
}

extension SchedulerSession {
    public var entries: [JobEntry] { state.entries }
    public var groups: [GroupEntry] { state.groups }

    public func entry(_ id: String) -> JobEntry? { state.entries.first { $0.id == id } }
    public func group(_ id: String) -> GroupEntry? { state.groups.first { $0.id == id } }
    public func isRunning(_ job: String) -> Bool { state.running[job] != nil }
    public func isRunningGroup(_ group: String) -> Bool { state.groupRuns[group] != nil }
    public func latest(_ job: String) -> RunRecord? { runs[job]?.first }
    public func run(_ id: String, job: String) -> RunRecord? { runs[job]?.first { $0.id == id } }

    /// The jobs of a group, in its order.
    public func entries(in group: String) -> [JobEntry] { state.entries.filter { $0.groupID == group } }
    /// The jobs that are in no group.
    public var looseEntries: [JobEntry] { state.entries.filter { $0.groupID == nil } }

    /// What a job is doing, as the lists show it. The same rule as `Engine.status(of:)`.
    public func status(of id: String) -> JobStatus {
        guard let entry = entry(id) else { return .new }
        if isRunning(id) { return .running }
        if entry.error != nil { return .fileError }
        // Pausing stops a schedule, so a job without one is never paused.
        if !entry.job.enabled, !entry.job.isManual { return .paused }
        switch latest(id)?.status {
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .stopped: return .stopped
        case .running: return .running
        case nil: return .new
        }
    }

    /// Starts a job now. Nil when it is already running or cannot be used.
    @discardableResult
    public func run(_ job: String) async throws -> RunRecord? {
        guard case .run(let record) = try await send(.run(job: job)) else { return nil }
        return record
    }

    public func stop(_ job: String) async throws { try await send(.stop(job: job)) }

    /// Runs a group's jobs. False when the group is already running or has nothing to run.
    @discardableResult
    public func runGroup(_ group: String, mode: GroupRun.Mode = .inOrder) async throws -> Bool {
        guard case .started(let started) = try await send(.runGroup(group: group, mode: mode)) else { return false }
        return started
    }

    public func stopGroup(_ group: String) async throws { try await send(.stopGroup(group: group)) }

    public func createJob(in group: String? = nil) async throws -> Job {
        guard case .job(let job) = try await send(.createJob(group: group)) else { throw ControlError.unexpected }
        return job
    }

    public func update(_ job: Job) async throws { try await send(.updateJob(job)) }
    public func deleteJob(_ id: String) async throws { try await send(.deleteJob(id)) }

    /// Moves a job into a group. Returns its new id.
    @discardableResult
    public func move(_ job: String, toGroup group: String) async throws -> String? {
        guard case .id(let id) = try await send(.moveJob(job: job, toGroup: group)) else { return nil }
        return id
    }

    /// Takes a job out of its group, into a file of its own. Returns its new id.
    @discardableResult
    public func removeFromGroup(_ job: String) async throws -> String? {
        guard case .id(let id) = try await send(.removeFromGroup(job: job)) else { return nil }
        return id
    }

    public func restoreLastValid(_ id: String) async throws { try await send(.restoreLastValid(id: id)) }

    /// Creates a group. Returns its id.
    @discardableResult
    public func createGroup(name: String) async throws -> String? {
        guard case .id(let id) = try await send(.createGroup(name: name)) else { return nil }
        return id
    }

    public func renameGroup(_ group: String, to name: String) async throws { try await send(.renameGroup(group: group, name: name)) }
    public func deleteGroup(_ id: String) async throws { try await send(.deleteGroup(id)) }
    public func reorder(group: String, from: Int, to: Int) async throws { try await send(.reorder(group: group, from: from, to: to)) }
    /// Looks at the jobs folder again.
    public func reload() async throws { try await send(.reload) }
    /// This copy changed the preferences all copies share: the others are told to read them again.
    public func settingsChanged() async throws { try await send(.settingsChanged) }
    public func newMCPToken() async throws { try await send(.newMCPToken) }
}

extension ControlError {
    /// The other copy gave an answer of the wrong kind.
    static let unexpected = ControlError("The copy of Scheduler that runs the jobs gave an answer this one does not understand.")
}
