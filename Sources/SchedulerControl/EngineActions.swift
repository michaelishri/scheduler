import Foundation
import SchedulerCore

/// What only the program around the engine can do for a client: the app, or a terminal version
/// that is running the jobs.
@MainActor
public protocol ControlHost: AnyObject {
    var mcpStatus: MCPStatus { get }
    /// The shared preferences were changed by another copy: read them again and act on them.
    func settingsChanged()
    func newMCPToken()
    /// Whether another copy may take the jobs over. The app says no: it is the one that takes over.
    var allowsHandover: Bool { get }
    /// The jobs are being handed to another copy: stop running them and let go of the lock, now.
    /// Clients stay connected until `resigned()`.
    func resign()
    /// The copy that asked has been told to go ahead.
    func resigned()
}

extension Engine {
    /// Carries out a client's request on this engine. The requests that are not about jobs
    /// (joining, preferences, handing over) are the control server's to answer.
    public func perform(_ request: ControlRequest) throws -> ControlResult {
        switch request {
        case .run(let job):
            return .run(runNow(job))
        case .stop(let job):
            stop(job)
        case .runGroup(let group, let mode):
            return .started(runGroup(group, mode: mode))
        case .stopGroup(let group):
            stopGroup(group)

        case .createJob(let group):
            return .job(try jobs.create(in: group))
        case .updateJob(let job):
            // A client can be a moment behind: saving a job that has just been deleted must not bring it back.
            guard jobs.entry(job.id) != nil else { throw ControlError("“\(job.name)” is no longer there.") }
            try jobs.update(job)
        case .deleteJob(let id):
            try delete(id)
        case .moveJob(let job, let group):
            return .id(try move(job, toGroup: group))
        case .removeFromGroup(let job):
            return .id(try removeFromGroup(job))
        case .restoreLastValid(let id):
            try jobs.restoreLastValid(id)

        case .createGroup(let name):
            return .id(try jobs.createGroup(name: name).id)
        case .renameGroup(let group, let name):
            try jobs.renameGroup(group, to: name)
        case .deleteGroup(let id):
            try deleteGroup(id)
        case .reorder(let group, let from, let to):
            try jobs.reorder(group, from: from, to: to)

        case .reload:
            jobs.reload()

        case .hello, .settingsChanged, .newMCPToken, .handover, .cancelHandover:
            throw ControlError("That is not something the jobs can be asked.")
        }
        return .done
    }

    /// What a client is sent about this engine, apart from run history.
    public func controlState(mcp: MCPStatus = MCPStatus()) -> ControlState {
        ControlState(
            entries: jobs.entries, groups: jobs.groups, running: runner.running,
            groupRuns: groupRuns, nextRuns: scheduler.nextRuns, mcp: mcp
        )
    }
}
