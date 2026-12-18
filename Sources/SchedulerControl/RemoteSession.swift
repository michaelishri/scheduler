import Foundation
import Observation
import SchedulerCore

/// The jobs, run by another copy of Scheduler that this one is connected to. It keeps a copy of
/// what that one knows, brought up to date as it changes, and passes requests on to it.
@MainActor
@Observable
public final class RemoteSession: SchedulerSession {
    public private(set) var owner = Participant(kind: "", pid: 0, version: "")
    public var isOwner: Bool { false }
    public private(set) var isOver = false
    public private(set) var state = ControlState()
    public private(set) var runs: [String: [RunRecord]] = [:]
    /// Why the owner said it was going, once it has.
    public private(set) var leaving: Leaving?

    @ObservationIgnored public var onMoved: (@MainActor (_ old: String, _ new: String) -> Void)?
    @ObservationIgnored public var onJobsChanged: (@MainActor () -> Void)?
    @ObservationIgnored public var onSettingsChanged: (@MainActor () -> Void)?
    /// The connection ended, with why if the owner said. This session is over.
    @ObservationIgnored public var onEnded: (@MainActor (Leaving?) -> Void)?

    @ObservationIgnored private var client: ControlClient?

    private init() {}

    /// Joins the copy listening at `path`. Nil when nobody is listening there, or it went away
    /// while this was joining. Throws when it turns this copy away, with why.
    public static func join(path: String, as me: Participant) async throws -> RemoteSession? {
        let session = RemoteSession()
        guard let client = ControlClient(
            path: path,
            onEvent: { [weak session] event in session?.apply(event) },
            onClose: { [weak session] in session?.ended() }
        ) else { return nil }
        session.client = client
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // The welcome is taken in at its place among the events, so none that follows it is lost
                // or applied before it.
                client.request(.hello(me)) { [weak session] result in
                    switch result {
                    case .success(.welcome(let welcome)):
                        session?.begin(welcome)
                        continuation.resume()
                    case .success:
                        continuation.resume(throwing: ControlError.unexpected)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch let error as ControlError where error == .disconnected {
            return nil
        }
        return session.isOver ? nil : session
    }

    private func begin(_ welcome: Welcome) {
        owner = welcome.owner
        state = welcome.state
        runs = welcome.runs
    }

    private func apply(_ event: ControlEvent) {
        switch event {
        case .state(let new, let moved):
            let jobsChanged = new.entries != state.entries || new.groups != state.groups
            if new != state { state = new }
            for move in moved { onMoved?(move.old, move.new) }
            if jobsChanged { onJobsChanged?() }
        case .runs(let job, let records):
            runs[job] = records.isEmpty ? nil : records
        case .settingsChanged:
            onSettingsChanged?()
        case .leaving(let why):
            leaving = why
        }
    }

    private func ended() {
        guard !isOver else { return }
        isOver = true
        onEnded?(leaving)
    }

    @discardableResult
    public func send(_ request: ControlRequest) async throws -> ControlResult {
        guard !isOver, let client else { throw ControlError.disconnected }
        return try await client.send(request)
    }

    /// Leaves. The owner carries on.
    public func close() {
        client?.close()
    }
}
