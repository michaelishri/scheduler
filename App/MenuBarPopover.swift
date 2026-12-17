import SchedulerCore
import SwiftUI

/// What the menu bar icon opens: every job at a glance, with Run and Stop.
struct MenuBarPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    /// The job whose latest output is opened by a click. Running jobs always show theirs.
    @State private var opened: String?

    var body: some View {
        let entries = model.engine.jobs.entries
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Scheduled jobs")
                    .font(.headline)
                Spacer()
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(nextText(now: context.date))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            if entries.isEmpty {
                Text("No jobs yet. Add one to run a script at a set time or every few minutes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            PopoverRow(entry: entry, opened: $opened)
                            if entry.id != entries.last?.id {
                                Divider().padding(.leading, 34)
                            }
                        }
                    }
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Button("Open Scheduler") { showMainWindow() }
                Button("New job…") {
                    model.newJob()
                    showMainWindow()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 360)
    }

    private func nextText(now: Date) -> String {
        guard let soonest = model.engine.scheduler.nextRuns.values.min() else { return "Nothing scheduled" }
        return "Next \(ScheduleText.next(soonest, now: now, calendar: .current))"
    }

    private func showMainWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

struct PopoverRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let entry: JobEntry
    @Binding var opened: String?

    var body: some View {
        let status = model.engine.status(of: entry.id)
        let running = status == .running
        let latest = model.engine.runs.latest(entry.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                StatusDot(status: status)
                    .padding(.top, 5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.job.name)
                        .lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Text(subtitle(now: context.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let latest {
                        HStack(spacing: 3) {
                            Text("\(ScheduleText.started(latest.start, now: .now, calendar: .current)) ·")
                            Text(latest.resultText).foregroundStyle(latest.status.color)
                            if running { ElapsedText(start: latest.start) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if running {
                    Button("Stop \(entry.job.name)", systemImage: "stop.fill") { model.stop(entry.id) }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.red)
                        .help("Stop \(entry.job.name)")
                } else {
                    Button("Run \(entry.job.name) now", systemImage: "play.fill") { model.runNow(entry.id) }
                        .labelStyle(.iconOnly)
                        .disabled(!entry.hasValidSettings || entry.job.scriptURL == nil)
                        .help("Run \(entry.job.name) now")
                }
            }
            if let latest, running || opened == entry.id {
                Text(tail(of: model.engine.runs.output(of: latest), running: running))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(4, reservesSpace: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.leading, 19)
                    .accessibilityLabel("Latest output")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            opened = opened == entry.id ? nil : entry.id
        }
        .contextMenu {
            Button("Show in Scheduler") {
                model.selection = entry.id
                model.tab = .runs
                openWindow(id: "main")
                NSApp.activate()
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func subtitle(now: Date) -> String {
        if entry.error != nil { return "File error · using last valid settings" }
        let summary = ScheduleText.summary(entry.job.schedule)
        if !entry.job.enabled { return "\(summary) · paused" }
        if entry.job.run.isEmpty { return "No script chosen" }
        guard let next = model.engine.scheduler.nextRuns[entry.id] else { return summary }
        return "\(summary) · next \(ScheduleText.next(next, now: now, calendar: .current))"
    }

    /// The last few lines of a run's output.
    private func tail(of output: String, running: Bool) -> String {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).suffix(4)
        if lines.isEmpty { return running ? "Waiting for output…" : "This run printed nothing." }
        return lines.joined(separator: "\n")
    }
}
