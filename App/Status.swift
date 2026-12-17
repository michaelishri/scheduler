import SchedulerCore
import SwiftUI

extension JobStatus {
    var color: Color {
        switch self {
        case .running: .blue
        case .succeeded: .green
        case .failed: .red
        case .stopped, .fileError: .orange
        case .paused, .new: .secondary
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
        case .running: "Running"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .stopped: "Stopped"
        }
    }

    var color: Color {
        switch self {
        case .running: .blue
        case .succeeded: .green
        case .failed: .red
        case .stopped: .orange
        }
    }
}

extension RunRecord {
    /// "Failed (exit 3)" where the detail helps.
    var resultText: String {
        switch status {
        case .failed:
            if let exitCode, exitCode != 0 { return "Failed (exit \(exitCode))" }
            if let signal { return "Failed (signal \(signal))" }
            return "Failed"
        default:
            return status.label
        }
    }

    var triggerText: String { trigger == .manual ? "Manual" : "Schedule" }
}

struct StatusDot: View {
    let status: JobStatus

    var body: some View {
        Group {
            if status == .paused || status == .new {
                // Nothing to report yet: an empty ring.
                Circle().strokeBorder(Color.secondary, lineWidth: 1.5)
            } else {
                Circle().fill(status.color)
            }
        }
        .frame(width: 9, height: 9)
        .accessibilityHidden(true)
    }
}

/// A small pill: "Live", "Paused", "File error".
struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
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
