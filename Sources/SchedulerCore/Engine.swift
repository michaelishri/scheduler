import Foundation
import Observation

/// What a job is doing, as the sidebar and menu bar show it.
public enum JobStatus: Equatable, Sendable {
    case running, fileError, paused, new, succeeded, failed, stopped
}

/// The whole working scheduler: job files, timing, running and history, wired together.
@MainActor
@Observable
public final class Engine {
    public struct Locations: Sendable {
        /// The folder of job files.
        public var jobs: URL
        /// Where run history and last valid copies of job files are kept.
        public var support: URL

        public init(jobs: URL, support: URL) {
            self.jobs = jobs
            self.support = support
        }

        /// `~/.config/scheduler/jobs` and `~/Library/Application Support/Scheduler`,
        /// or both under `$SCHEDULER_HOME` when that is set (for trying things out safely).
        public static var standard: Locations {
            if let override = ProcessInfo.processInfo.environment["SCHEDULER_HOME"], !override.isEmpty {
                let base = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
                return Locations(jobs: base.appendingPathComponent("jobs"), support: base.appendingPathComponent("support"))
            }
            let home = FileManager.default.homeDirectoryForCurrentUser
            return Locations(
                jobs: home.appendingPathComponent(".config/scheduler/jobs"),
                support: home.appendingPathComponent("Library/Application Support/Scheduler")
            )
        }
    }

    public let jobs: JobStore
    public let runs: RunStore
    public let scheduler: Scheduler
    public let runner: JobRunner
    public let locations: Locations

    public init(locations: Locations = .standard, clock: SchedulerClock? = nil, calendar: Calendar = .autoupdatingCurrent) {
        self.locations = locations
        let clock = clock ?? SystemClock()
        jobs = JobStore(directory: locations.jobs, cacheDirectory: locations.support.appendingPathComponent("last-valid"))
        runs = RunStore(root: locations.support.appendingPathComponent("runs"))
        scheduler = Scheduler(clock: clock, calendar: calendar)
        runner = JobRunner(store: runs, now: { clock.now })

        jobs.didChange = { [weak self] in
            guard let self else { return }
            self.scheduler.setJobs(self.jobs.jobs)
        }
        scheduler.onFire = { [weak self] id, _ in
            self?.runScheduled(id)
        }
    }

    /// Loads everything from disk and starts timing jobs.
    public func start(watching: Bool = true) {
        runs.load()
        jobs.reload()
        scheduler.setJobs(jobs.jobs)
        if watching { jobs.startWatching() }
    }

    private func runScheduled(_ id: String) {
        // A job never overlaps itself: if the last run is still going, this one is skipped.
        guard let entry = jobs.entry(id), entry.hasValidSettings, !runner.isRunning(id) else { return }
        runner.start(entry.job, trigger: .schedule)
    }

    public func runNow(_ id: String) {
        guard let entry = jobs.entry(id), entry.hasValidSettings else { return }
        runner.start(entry.job, trigger: .manual)
    }

    public func stop(_ id: String) {
        runner.stop(id)
    }

    public func isRunning(_ id: String) -> Bool { runner.isRunning(id) }

    /// Stops the job if it is running, moves its file to the Trash and removes its run history.
    public func delete(_ id: String) throws {
        runner.stop(id)
        try jobs.delete(id)
        runs.removeAll(jobID: id)
    }

    public func status(of id: String) -> JobStatus {
        guard let entry = jobs.entry(id) else { return .new }
        if runner.isRunning(id) { return .running }
        if entry.error != nil { return .fileError }
        if !entry.job.enabled { return .paused }
        switch runs.latest(id)?.status {
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .stopped: return .stopped
        case .running: return .running
        case nil: return .new
        }
    }

    /// The Mac woke up: run what was missed, per the scheduler's rules.
    public func systemDidWake() { scheduler.tick() }

    /// The clock or time zone was changed by hand.
    public func clockDidChange() { scheduler.clockChanged() }

    /// The app is quitting.
    public func shutdown() {
        scheduler.stop()
        jobs.stopWatching()
        runner.shutdown()
    }
}
