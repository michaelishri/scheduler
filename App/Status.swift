import SchedulerCore
import SwiftUI

extension JobStatus {
    var color: Color {
        switch self {
        case .running: Theme.run
        case .succeeded: Theme.ok
        case .failed, .fileError: Theme.fail
        case .stopped, .paused, .new: Theme.secondary
        }
    }

    /// The word shown beside a job. A healthy job needs none.
    var badge: String {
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

    var spoken: String { self == .succeeded ? "Last run succeeded" : badge }
}

extension RunStatus {
    var label: String {
        switch self {
        case .running: "Running…"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .stopped: "Stopped"
        }
    }

    var color: Color {
        switch self {
        case .running: Theme.run
        case .succeeded: Theme.ok
        case .failed: Theme.fail
        case .stopped: Theme.secondary
        }
    }
}

extension RunRecord {
    var triggerText: String {
        switch trigger {
        case .schedule: startTrigger?.clockSchedule.map(ScheduleText.summary) ?? "Schedule"
        case .afterSuccess: "After \(sourceName ?? startTrigger?.source ?? "success")"
        case .manual: "Manual"
        case .group: "Group run"
        case .agent: "Agent"
        }
    }

    /// The last line under a finished run's output: "exit 0 · 0.4s".
    var footer: String? {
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

    /// What the output panel shows: the command, what it printed, and how it ended.
    func transcript(command: String, output: String) -> String {
        var text = "$ \(command)\n\(output)"
        guard let footer else { return text }
        if !output.isEmpty, !output.hasSuffix("\n") { text += "\n" }
        return text + footer
    }
}

struct StatusDot: View {
    let status: JobStatus

    var body: some View {
        Circle()
            .fill(status.color)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// How long a run has been going, ticking each second.
struct ElapsedText: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            Text(ScheduleText.elapsed(context.date.timeIntervalSince(start)))
                .monospacedDigit()
        }
    }
}
