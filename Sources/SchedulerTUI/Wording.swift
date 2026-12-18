import Foundation
import SchedulerCore

// The words the app uses for the same things (App/Status.swift, App/Sidebar.swift), so both say them alike.

extension JobStatus {
    /// The word shown beside a job. A healthy job needs none.
    public var badge: String {
        switch self {
        case .running: "Running"
        case .succeeded: ""
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .paused: "Paused"
        case .new: "New"
        case .fileError: "File error"
        }
    }
}

extension RunStatus {
    public var label: String {
        switch self {
        case .running: "Running…"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .stopped: "Stopped"
        }
    }
}

extension RunRecord {
    public var triggerText: String {
        switch trigger {
        case .schedule: "Schedule"
        case .manual: "Manual"
        case .group: "Group run"
        case .agent: "Agent"
        }
    }

    /// The last line under a finished run's output: "exit 0 · 0.4s".
    public var footer: String? {
        let time = duration.map { " · \(ScheduleText.duration($0))" } ?? ""
        switch status {
        case .running: return nil
        case .stopped: return "stopped\(time)"
        case .succeeded: return "exit \(exitCode ?? 0)\(time)"
        case .failed:
            if let exitCode { return "exit \(exitCode)\(time)" }
            if let signal { return "ended by signal \(signal)\(time)" }
            return "did not start"
        }
    }
}

extension JobEntry {
    /// Why this job cannot run as it is, if it cannot.
    public var problem: String? {
        if error != nil, !hasValidSettings { return "Cannot run until the file is fixed" }
        if job.run.isEmpty { return "No script chosen" }
        return nil
    }

    /// The second line of the job's row in the Groups list: when it runs, or what is wrong.
    public var scheduleLine: String { problem ?? ScheduleText.summary(job.schedule) }

    /// The second line of the job's row in the Activity list: what it did last, and the group it is in.
    public func activityLine(latest: RunRecord?, group: String?, now: Date = .now, calendar: Calendar = .current) -> String {
        let what: String
        if let latest {
            what = latest.status == .running
                ? ScheduleText.running(now.timeIntervalSince(latest.start))
                : ScheduleText.lastRan(latest.start, now: now, calendar: calendar)
        } else {
            what = problem ?? "Not run yet"
        }
        return [what, group].compactMap { $0 }.joined(separator: " · ")
    }
}
