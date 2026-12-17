import SchedulerCore
import SwiftUI

/// What the menu bar icon opens: every job at a glance, with Run and Stop.
struct MenuBarPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let entries = model.engine.jobs.entries
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Scheduled jobs")
                    .font(.system(size: 13, weight: .bold))
                    .line()
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(nextText(now: context.date))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 8)

            if entries.isEmpty {
                Text("No jobs yet. Add one to run a script at a set time or every few minutes.")
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(entries) { entry in
                            PopoverRow(entry: entry)
                        }
                    }
                }
                .frame(maxHeight: 520)
                .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack(spacing: 8) {
                    Button("Open Scheduler") { showMainWindow() }
                        .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder, fill: true))
                    Button("New job…") {
                        model.newJob()
                        showMainWindow()
                    }
                    .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder, fill: true))
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
            }
            .padding(.top, 4)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .padding(8)
        .frame(width: 360)
        .background(Theme.surface)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: JobEntry

    var body: some View {
        let status = model.engine.status(of: entry.id)
        let running = status == .running
        let latest = model.engine.runs.latest(entry.id)
        // The job picked in the window shows its latest output here; so does anything running.
        let open = latest != nil && (running || entry.id == model.selection)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    model.selection = entry.id
                } label: {
                    HStack(spacing: 10) {
                        StatusDot(status: status)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(entry.job.name)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                                .line()
                            TimelineView(.periodic(from: .now, by: 15)) { context in
                                Text(subtitle(now: context.date))
                                    .font(Theme.caption)
                                    .foregroundStyle(entry.error != nil ? Theme.fail : Theme.secondary)
                                    .lineLimit(1)
                                    .line(12)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 6)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows this job's latest output")

                Button {
                    if running { model.stop(entry.id) } else { model.runNow(entry.id) }
                } label: {
                    Glyph(running ? .stop : .play, scale: 0.9)
                        .foregroundStyle(running ? Theme.fail : Theme.text)
                        // A triangle looks centred a touch to the right of its box's middle.
                        .offset(x: running ? 0 : 1)
                        .frame(width: 30, height: 30)
                        .background(Theme.control, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.fieldBorder))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!running && (!entry.hasValidSettings || entry.job.scriptURL == nil))
                .accessibilityLabel(running ? "Stop \(entry.job.name)" : "Run \(entry.job.name) now")
                .help(running ? "Stop \(entry.job.name)" : "Run \(entry.job.name) now")
            }
            .padding(.trailing, 8)

            if open, let latest {
                VStack(alignment: .leading, spacing: 6) {
                    // One row per line, cut short rather than wrapped: this is a glance, not the full output.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(tail(of: latest).enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(height: Self.peekLine)
                        }
                        if running {
                            TimelineView(.periodic(from: .now, by: 0.55)) { context in
                                let shown = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.55) % 2 == 0
                                Rectangle()
                                    .fill(Theme.terminalText)
                                    .frame(width: 7, height: 13)
                                    .opacity(shown ? 1 : 0)
                                    .frame(height: Self.peekLine)
                            }
                        }
                    }
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.terminalText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Theme.terminal, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Latest output")
                    HStack(spacing: 4) {
                        Text("\(ScheduleText.started(latest.start, now: .now, calendar: .current)) · \(latest.status.label)")
                        if running { ElapsedText(start: latest.start) }
                    }
                    .font(Theme.label)
                    .foregroundStyle(latest.status.color)
                    .lineLimit(1)
                    .line(12)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .background(open ? Theme.popSelection : Color.clear, in: RoundedRectangle(cornerRadius: 10))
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
        return "\(summary) · next \(ScheduleText.nextShort(next, now: now, calendar: .current))"
    }

    /// The height of one line of the output peek: 1.55 times its 11 pt font.
    private static let peekLine: CGFloat = 11 * 1.55

    /// The last few lines of a run, as the output panel would show it.
    private func tail(of run: RunRecord) -> [String] {
        let transcript = run.transcript(
            command: entry.job.scriptURL.map { Job.abbreviate($0) } ?? entry.job.run,
            output: model.engine.runs.output(of: run)
        )
        var lines = transcript.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        // Seven rows in all: while it runs, the last one holds the cursor.
        return lines.suffix(run.status == .running ? 6 : 7).map(String.init)
    }
}
