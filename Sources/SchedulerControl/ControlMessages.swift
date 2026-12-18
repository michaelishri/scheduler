import Foundation
import SchedulerCore

/// The messages copies of Scheduler exchange over the control socket (`MCPAccess.controlSocketPath`).
///
/// One copy runs the jobs: the owner (see `OwnerLock`). Every other copy is its client. A client
/// sends requests and gets a reply to each; the owner also sends events on its own, whenever what it
/// knows changes. Each message is one line of JSON.
public enum ControlProtocol {
    /// Raised whenever a message changes in a way a copy built before the change would misread.
    public static let version = 1
}

/// One copy of Scheduler, as it introduces itself.
public struct Participant: Codable, Equatable, Sendable {
    /// `OwnerLock.app` or `OwnerLock.terminal`.
    public var kind: String
    public var pid: Int32
    /// The copy's own version, as shown to people.
    public var version: String
    public var protocolVersion: Int

    public init(kind: String, pid: Int32 = getpid(), version: String, protocolVersion: Int = ControlProtocol.version) {
        self.kind = kind
        self.pid = pid
        self.version = version
        self.protocolVersion = protocolVersion
    }
}

/// How the owner's MCP server is doing, for the settings screen of a client.
public struct MCPStatus: Codable, Equatable, Sendable {
    public enum State: Codable, Equatable, Sendable {
        case off
        case starting
        case listening(port: Int)
        case failed(String)
    }

    public var state: State
    /// How many clients are connected through the `scheduler-mcp` command.
    public var helperConnections: Int

    public init(state: State = .off, helperConnections: Int = 0) {
        self.state = state
        self.helperConnections = helperConnections
    }
}

/// Everything the owner knows that changes, except run history, which is sent job by job.
public struct ControlState: Codable, Equatable, Sendable {
    public var entries: [JobEntry]
    public var groups: [GroupEntry]
    /// The run each running job is on, by job id.
    public var running: [String: String]
    public var groupRuns: [String: GroupRun]
    /// When each job with a schedule runs next, by job id.
    public var nextRuns: [String: Date]
    public var mcp: MCPStatus

    public init(
        entries: [JobEntry] = [], groups: [GroupEntry] = [], running: [String: String] = [:],
        groupRuns: [String: GroupRun] = [:], nextRuns: [String: Date] = [:], mcp: MCPStatus = MCPStatus()
    ) {
        self.entries = entries
        self.groups = groups
        self.running = running
        self.groupRuns = groupRuns
        self.nextRuns = nextRuns
        self.mcp = mcp
    }
}

/// What a client is told when it joins.
public struct Welcome: Codable, Equatable, Sendable {
    public var owner: Participant
    public var state: ControlState
    /// Run history, newest first, by job id.
    public var runs: [String: [RunRecord]]

    public init(owner: Participant, state: ControlState, runs: [String: [RunRecord]]) {
        self.owner = owner
        self.state = state
        self.runs = runs
    }
}

/// How a copy that wants to run the jobs itself asks the owner to stop.
public enum HandoverMode: String, Codable, Sendable {
    /// Only if nothing is running right now.
    case ifIdle
    /// As soon as nothing is running. The reply comes then.
    case whenIdle
    /// Now: what is running is stopped.
    case now
}

public enum HandoverAnswer: Codable, Equatable, Sendable {
    /// The owner has stopped and let go of the lock: take it.
    case granted
    /// Jobs are running, this many.
    case busy(running: Int)
    /// The owner keeps the jobs, with why.
    case refused(String)
}

/// What a client asks of the owner.
public enum ControlRequest: Codable, Equatable, Sendable {
    /// Must come first. The reply is `.welcome`, and events follow from then on.
    case hello(Participant)

    case run(job: String)
    case stop(job: String)
    case runGroup(group: String, mode: GroupRun.Mode)
    case stopGroup(group: String)

    /// A new job, on its own or at the end of a group.
    case createJob(group: String?)
    case updateJob(Job)
    case deleteJob(String)
    case moveJob(job: String, toGroup: String)
    case removeFromGroup(job: String)
    /// Puts back the last valid version of a broken job or group file.
    case restoreLastValid(id: String)

    case createGroup(name: String)
    case renameGroup(group: String, name: String)
    case deleteGroup(String)
    case reorder(group: String, from: Int, to: Int)

    /// Look at the jobs folder again, in case a change on disk was missed.
    case reload
    /// The shared preferences were changed by the client: read them again.
    case settingsChanged
    case newMCPToken

    case handover(HandoverMode)
    /// Stop waiting for an earlier `.handover(.whenIdle)`.
    case cancelHandover
}

/// The owner's reply to a request that could be carried out.
public enum ControlResult: Codable, Equatable, Sendable {
    case done
    case welcome(Welcome)
    /// The run that was started, or nil when the job is already running or cannot be used.
    case run(RunRecord?)
    /// Whether a group's run was started.
    case started(Bool)
    case job(Job)
    /// An id: of a new group, or of a job after it moved (nil when it could not move because it is running).
    case id(String?)
    case handover(HandoverAnswer)
}

/// Why the owner is about to stop being the owner.
public enum Leaving: String, Codable, Sendable {
    /// It is quitting. One of its clients takes over.
    case quitting
    /// Another copy asked for the jobs and is taking them.
    case handingOver
}

/// A job whose id changed because it moved into or out of a group.
public struct Move: Codable, Equatable, Sendable {
    public var old: String
    public var new: String

    public init(old: String, new: String) {
        self.old = old
        self.new = new
    }
}

/// What the owner tells every client, unasked.
public enum ControlEvent: Codable, Equatable, Sendable {
    /// What the owner knows now, with the jobs that moved since the last time it said so.
    case state(ControlState, moved: [Move])
    /// A job's run history as it is now, newest first. Empty when it has none left.
    case runs(job: String, records: [RunRecord])
    /// The shared preferences were changed by another copy.
    case settingsChanged
    case leaving(Leaving)
}

/// A request that could not be carried out, in words for a person.
public struct ControlError: LocalizedError, Equatable, Sendable {
    public var message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }

    /// The connection to the owner ended before a reply came.
    public static let disconnected = ControlError("The copy of Scheduler that runs the jobs went away.")
}

/// One line on the wire: a request with its number, the reply to a numbered request, or an event.
struct ControlEnvelope: Codable {
    var id: Int?
    var request: ControlRequest?
    var result: ControlResult?
    var error: String?
    var event: ControlEvent?

    static func encode(_ envelope: ControlEnvelope) -> Data {
        // Every type here encodes without fail.
        (try? JSONEncoder().encode(envelope)) ?? Data("{}".utf8)
    }

    static func decode(_ line: Data) -> ControlEnvelope? {
        try? JSONDecoder().decode(ControlEnvelope.self, from: line)
    }
}
