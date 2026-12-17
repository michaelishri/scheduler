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

    /// Replaces the set of jobs. A job whose schedule did not change keeps its due time.
    public func setJobs(_ list: [Job]) {
        let now = clock.now
        var nextJobs: [String: Job] = [:]
        var next: [String: Date] = [:]
        for job in list where job.isSchedulable {
            nextJobs[job.id] = job
            if let old = jobs[job.id], old.schedule == job.schedule, let kept = nextRuns[job.id] {
                next[job.id] = kept
            } else {
                next[job.id] = job.schedule.nextRun(after: now, calendar: calendar)
            }
        }
        jobs = nextJobs
        nextRuns = next
        arm()
    }

    /// Fires every job that is due. Called by the timer, and again when the Mac wakes.
    public func tick() {
        let now = clock.now
        for (id, due) in nextRuns.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) where due <= now {
            guard let job = jobs[id] else { continue }
            nextRuns[id] = job.schedule.nextRun(after: now, calendar: calendar)
            let missed = now.timeIntervalSince(due) > lateTolerance
            if missed, case .every = job.schedule {
                // An interval job that slept through its time just picks up the grid again.
                continue
            }
            // On time, or an "at a time" job that was missed: run it once now.
            onFire?(id, due)
        }
        arm()
    }

    /// Works every due time out again after the clock or time zone was changed. Fires nothing.
    public func clockChanged() {
        let now = clock.now
        for (id, job) in jobs {
            nextRuns[id] = job.schedule.nextRun(after: now, calendar: calendar)
        }
        arm()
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
