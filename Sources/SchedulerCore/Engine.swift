import Foundation
import Observation

/// What a job is doing, as the sidebar and menu bar show it.
public enum JobStatus: Hashable, Sendable {
    case running, fileError, paused, new, succeeded, failed, stopped
}

/// A group being run, in order or all together: where it has got to.
public struct GroupRun: Equatable, Sendable {
    /// One job after another, or every job at once.
    public enum Mode: String, Sendable { case inOrder, together }

    public let groupID: String
    public let mode: Mode
    /// The group's jobs as they were, in order, when the run began.
    public let jobIDs: [String]
    public let started: Date
    /// True when an agent connected over MCP started it, not someone at the window.
    public let byAgent: Bool
    /// In order: the position of the job whose turn it is.
    public var index = 0
    /// The run this started for each job it has started, by job id.
    public var runIDs: [String: String] = [:]
    /// Together: the jobs this started that have not ended yet.
    public var pending: Set<String> = []
    public var stopRequested = false

    public init(groupID: String, mode: Mode = .inOrder, jobIDs: [String], started: Date, byAgent: Bool = false) {
        self.groupID = groupID
        self.mode = mode
        self.jobIDs = jobIDs
        self.started = started
        self.byAgent = byAgent
    }

    /// In order: the job whose turn it is, or nil once every job has had its turn.
    public var current: String? { mode == .inOrder && jobIDs.indices.contains(index) ? jobIDs[index] : nil }

    /// Where a job stands in this run: done, at its turn (or still going), or still to come.
    /// Nil for a job that is not part of it.
    public func step(of jobID: String) -> Step? {
        guard let position = jobIDs.firstIndex(of: jobID) else { return nil }
        switch mode {
        case .inOrder:
            return position < index ? .done : position == index ? .current : .waiting
        case .together:
            // A job that was already running when this began was left alone, and is not part of it.
            guard runIDs[jobID] != nil else { return nil }
            return pending.contains(jobID) ? .current : .done
        }
    }

    public enum Step: Sendable { case done, current, waiting }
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
    /// The groups being run right now, in order or together, by group id.
    public private(set) var groupRuns: [String: GroupRun] = [:]
    /// Called when a job's id changes because it moved into or out of a group, with the old and the new id.
    @ObservationIgnored public var onMoved: ((_ old: String, _ new: String) -> Void)?
    /// Called after the jobs or groups changed, from here or on disk.
    @ObservationIgnored public var onJobsChanged: (() -> Void)?
    /// True while a job is being moved, so the two notices above arrive in that order.
    @ObservationIgnored private var moving = false

    @ObservationIgnored private let now: () -> Date
    /// True while a group run is starting its next job, so that job's own "finished" notice is not acted on twice.
    @ObservationIgnored private var launching = false

    public init(locations: Locations = .standard, clock: SchedulerClock? = nil, calendar: Calendar = .autoupdatingCurrent) {
        self.locations = locations
        let clock = clock ?? SystemClock()
        now = { clock.now }
        jobs = JobStore(
            directory: locations.jobs,
            cacheDirectory: locations.support.appendingPathComponent("last-valid"),
            counterURL: locations.support.appendingPathComponent("last-job-number")
        )
        runs = RunStore(root: locations.support.appendingPathComponent("runs"))
        scheduler = Scheduler(clock: clock, calendar: calendar)
        runner = JobRunner(store: runs, now: { clock.now })

        jobs.didChange = { [weak self] in
            guard let self else { return }
            self.scheduler.setJobs(self.jobs.jobs)
            if !self.moving { self.onJobsChanged?() }
        }
        scheduler.onDue = { [weak self] id, trigger in
            self?.runScheduled(id, trigger)
        }
        runner.onFinish = { [weak self] id, run in
            self?.finished(id, run)
        }
    }

    /// Loads everything from disk and starts timing jobs.
    public func start(watching: Bool = true) {
        runs.load()
        jobs.reload()
        scheduler.setJobs(jobs.jobs)
        if watching { jobs.startWatching() }
    }

    private func runScheduled(_ id: String, _ cause: StartTrigger) {
        // A job never overlaps itself: if the last run is still going, this one is skipped.
        guard let entry = jobs.entry(id), entry.hasValidSettings, !runner.isRunning(id) else { return }
        runner.start(entry.job, trigger: .schedule, cause: cause)
    }

    /// Starts a job now. Returns the run, or nil when the job is already running or cannot be used.
    @discardableResult
    public func runNow(_ id: String, trigger: RunTrigger = .manual) -> RunRecord? {
        guard let entry = jobs.entry(id), entry.hasValidSettings else { return nil }
        return runner.start(entry.job, trigger: trigger)
    }

    public func stop(_ id: String) {
        runner.stop(id)
    }

    public func isRunning(_ id: String) -> Bool { runner.isRunning(id) }

    /// Stops the job if it is running, removes it (a job on its own has its file moved to the Trash)
    /// and removes its run history.
    public func delete(_ id: String) throws {
        runner.stop(id)
        try jobs.delete(id)
        runs.removeAll(jobID: id)
    }

    // MARK: Groups

    /// Runs a group's jobs.
    ///
    /// In order: one after another, top to bottom, stopping at the first that does not succeed.
    /// Together: all at once. A job that is already running is left alone, one failing does not stop
    /// the others, and the run lasts until every job it started has ended.
    ///
    /// Returns false when nothing was started: the group is already being run, is empty or cannot be used.
    @discardableResult
    public func runGroup(_ id: String, mode: GroupRun.Mode = .inOrder, byAgent: Bool = false) -> Bool {
        guard groupRuns[id] == nil, let group = jobs.group(id), group.hasValidSettings, !group.jobIDs.isEmpty else { return false }
        var run = GroupRun(groupID: id, mode: mode, jobIDs: group.jobIDs, started: now(), byAgent: byAgent)
        guard mode == .together else {
            groupRuns[id] = run
            advance(id)
            return true
        }
        launching = true
        for jobID in group.jobIDs {
            // A job never overlaps itself.
            guard let entry = jobs.entry(jobID), entry.hasValidSettings, !runner.isRunning(jobID),
                  let record = runner.start(entry.job, trigger: .group) else { continue }
            run.runIDs[jobID] = record.id
            // One that could not be started has already ended, as a failure.
            if record.status == .running { run.pending.insert(jobID) }
        }
        launching = false
        if !run.pending.isEmpty { groupRuns[id] = run }
        return !run.runIDs.isEmpty
    }

    /// Ends a group's run. In order: stops the job it has reached. Together: stops every job it started that is still going.
    public func stopGroup(_ id: String) {
        guard var run = groupRuns[id] else { return }
        run.stopRequested = true
        groupRuns[id] = run
        if run.mode == .together {
            let live = run.pending.filter { runner.isRunning($0) }
            // The run ends as the last of them does.
            if live.isEmpty { groupRuns[id] = nil } else { live.forEach { runner.stop($0) } }
            return
        }
        if let jobID = run.current, run.runIDs[jobID] != nil, runner.isRunning(jobID) {
            // When that job ends, the run in order ends with it.
            runner.stop(jobID)
        } else {
            groupRuns[id] = nil
        }
    }

    public func isRunningGroup(_ id: String) -> Bool { groupRuns[id] != nil }

    /// Starts the job whose turn it is, skipping any that were removed since the run began.
    private func advance(_ groupID: String) {
        guard var run = groupRuns[groupID] else { return }
        while let jobID = run.current, !run.stopRequested {
            guard let entry = jobs.entry(jobID), entry.hasValidSettings else {
                run.index += 1
                continue
            }
            if runner.isRunning(jobID) {
                // A run of its own is still going. A job never overlaps itself, so its turn waits for that to end.
                groupRuns[groupID] = run
                return
            }
            launching = true
            let record = runner.start(entry.job, trigger: .group)
            launching = false
            guard let record else { break }
            run.runIDs[jobID] = record.id
            if record.status == .running {
                groupRuns[groupID] = run
                return
            }
            // It ended at once: it could not be started, which counts as a failure.
            guard record.status == .succeeded else { break }
            run.index += 1
        }
        groupRuns[groupID] = nil
    }

    // Carry the originating group's membership through indirect starts too.
    @ObservationIgnored private var exclusions: [String: Set<String>] = [:]

    private func finished(_ id: String, _ runID: String) {
        var excluded = exclusions.removeValue(forKey: runID) ?? []
        if let group = Job.groupID(of: id), let run = groupRuns[group], run.runIDs[id] == runID {
            excluded.formUnion(run.jobIDs)
        }
        let record = runs.run(runID, job: id)
        jobFinished(id)
        guard record?.status == .succeeded, let source = jobs.entry(id), source.hasValidSettings else { return }
        let cause = StartTrigger.afterSuccess(jobID: id)
        for target in jobs.jobs where target.enabled && target.scriptURL != nil && target.startTriggers.contains(cause) {
            guard !excluded.contains(target.id), !runner.isRunning(target.id),
                  jobs.problem(source: id, target: target.id) == nil else { continue }
            if let started = runner.start(target, trigger: .afterSuccess, cause: cause,
                                          sourceName: source.job.name, sourceRunID: runID),
               started.status == .running, !excluded.isEmpty {
                exclusions[started.id] = excluded
            }
        }
    }

    private func jobFinished(_ jobID: String) {
        guard !launching, let groupID = Job.groupID(of: jobID), var run = groupRuns[groupID] else { return }
        if run.mode == .together {
            // A job has one run at a time, so the one that just ended is the one this started.
            guard run.pending.remove(jobID) != nil else { return }
            groupRuns[groupID] = run.pending.isEmpty ? nil : run
            return
        }
        guard run.current == jobID else { return }
        guard let runID = run.runIDs[jobID] else {
            // The run that was in the way has ended: now it is this job's turn.
            advance(groupID)
            return
        }
        guard runs.run(runID, job: jobID)?.status == .succeeded, !run.stopRequested else {
            groupRuns[groupID] = nil
            return
        }
        run.index += 1
        groupRuns[groupID] = run
        advance(groupID)
    }

    /// Stops the group's jobs, moves its file to the Trash and removes their run history.
    public func deleteGroup(_ id: String) throws {
        groupRuns[id] = nil
        for entry in jobs.entries(in: id) { runner.stop(entry.id) }
        try jobs.deleteGroup(id)
        runs.removeAll(group: id)
    }

    /// Moves a job to the end of a group, with its run history. Returns its new id, or nil while it is running.
    public func move(_ jobID: String, toGroup groupID: String) throws -> String? {
        guard !runner.isRunning(jobID) else { return nil }
        return try relocate(jobID) { try jobs.move(jobID, toGroup: groupID) }
    }

    /// Changes a job's id by moving it, takes its run history along, and says so: first that it moved, then that the jobs changed.
    private func relocate(_ jobID: String, _ change: () throws -> String) throws -> String {
        moving = true
        let moved: String
        do {
            moved = try change()
        } catch {
            moving = false
            throw error
        }
        runs.move(jobID: jobID, to: moved)
        moving = false
        if moved != jobID { onMoved?(jobID, moved) }
        onJobsChanged?()
        return moved
    }

    /// Takes a job out of its group, with its run history. Returns its new id, or nil while it is running.
    public func removeFromGroup(_ jobID: String) throws -> String? {
        guard !runner.isRunning(jobID) else { return nil }
        return try relocate(jobID) { try jobs.removeFromGroup(jobID) }
    }

    public func status(of id: String) -> JobStatus {
        guard let entry = jobs.entry(id) else { return .new }
        if runner.isRunning(id) { return .running }
        if entry.error != nil { return .fileError }
        // Pausing stops a schedule, so a job without one is never paused.
        if !entry.job.enabled, !entry.job.isManual { return .paused }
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
        groupRuns = [:]
        scheduler.stop()
        jobs.stopWatching()
        runner.shutdown()
    }
}
