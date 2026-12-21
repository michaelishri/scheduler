import Foundation
import Observation

/// Where the scheduler gets the time and its wake-ups from, so tests can supply a fake.
@MainActor
public protocol SchedulerClock: AnyObject {
    var now: Date { get }
    /// Calls `handler` once the wall clock reaches `date`. Replaces any earlier request.
    func wake(at date: Date, handler: @escaping @MainActor () -> Void)
    func cancelWake()
}

/// The real clock. Its timer follows the wall clock, so it fires (late) after the Mac wakes from sleep.
@MainActor
public final class SystemClock: SchedulerClock {
    private var timer: DispatchSourceTimer?

    public init() {}

    public var now: Date { Date() }

    public func wake(at date: Date, handler: @escaping @MainActor () -> Void) {
        cancelWake()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + max(0, date.timeIntervalSinceNow), leeway: .milliseconds(100))
        timer.setEventHandler { MainActor.assumeIsolated { handler() } }
        timer.resume()
        self.timer = timer
    }

    public func cancelWake() {
        timer?.cancel()
        timer = nil
    }
}

/// Decides when each job is due. It does not run anything itself: `onFire` does.
@MainActor
@Observable
public final class Scheduler {
    /// The next time each scheduled job is due, by job id.
    public private(set) var nextRuns: [String: Date] = [:]
    /// Called for each job that is due, with the time it was due.
    @ObservationIgnored public var onFire: ((_ jobID: String, _ due: Date) -> Void)?
    /// A run later than this counts as missed (the Mac was asleep) rather than on time.
    @ObservationIgnored public var lateTolerance: TimeInterval = 90

    @ObservationIgnored private var jobs: [String: Job] = [:]
    @ObservationIgnored private let clock: SchedulerClock
    @ObservationIgnored private let calendar: Calendar

    public init(clock: SchedulerClock, calendar: Calendar = .autoupdatingCurrent) {
        self.clock = clock
        self.calendar = calendar
    }

    @ObservationIgnored private var deadlines: [String: [StartTrigger: Date]] = [:]
    @ObservationIgnored public var onDue: ((String, StartTrigger) -> Void)?

    public func setJobs(_ list: [Job]) {
        let now = clock.now
        var next: [String: [StartTrigger: Date]] = [:]
        jobs = [:]
        for job in list where job.isSchedulable {
            jobs[job.id] = job
            for trigger in job.startTriggers where trigger.source == nil {
                next[job.id, default: [:]][trigger] = deadlines[job.id]?[trigger]
                    ?? trigger.clockSchedule?.nextRun(after: now, calendar: calendar)
            }
        }
        deadlines = next
        refresh()
    }

    private func refresh() {
        nextRuns = deadlines.compactMapValues { $0.values.min() }
        arm()
    }

    /// Advance every due trigger, firing at most once per job per wake.
    public func tick() {
        let now = clock.now
        for (id, due) in nextRuns.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) where due <= now {
            guard let job = jobs[id] else { continue }
            var first: (StartTrigger, Date)?
            for trigger in job.startTriggers {
                guard let date = deadlines[id]?[trigger], date <= now else { continue }
                deadlines[id]?[trigger] = trigger.clockSchedule?.nextRun(after: now, calendar: calendar)
                if case .every = trigger, now.timeIntervalSince(date) > lateTolerance { continue }
                if date < (first?.1 ?? .distantFuture) { first = (trigger, date) }
            }
            if let (trigger, date) = first {
                onDue?(id, trigger)
                onFire?(id, date)
            }
        }
        refresh()
    }

    public func clockChanged() {
        deadlines.removeAll()
        setJobs(Array(jobs.values))
    }

    public func stop() {
        clock.cancelWake()
    }

    private func arm() {
        guard let soonest = nextRuns.values.min() else {
            clock.cancelWake()
            return
        }
        clock.wake(at: soonest) { [weak self] in self?.tick() }
    }
}
