import SchedulerCore
import SwiftUI

/// What the menu bar icon opens: what is running and the latest results, with Run and Stop.
struct MenuBarPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    /// How many finished jobs are listed under what is running.
    private static let latestCount = 5

    var body: some View {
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
            .padding(.bottom, 4)

            TimelineView(.everyMinute) { context in
                let items = Activity.items(model.engine, now: context.date)
                let running = items.filter { $0.bucket == .running }
                let latest = Array(items.filter { $0.bucket != .running }.prefix(Self.latestCount))
                if items.isEmpty {
                    Text("No jobs yet. Add one to run a script at a set time, every few minutes, or only when you start it.")
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            if !running.isEmpty {
                                heading("Running")
                                ForEach(running) { PopoverRow(item: $0) }
                            }
                            if !latest.isEmpty {
                                // Before anything has run there are no results yet, only jobs.
                                heading(latest.contains { $0.latest != nil } ? "Latest" : "Jobs")
                                ForEach(latest) { PopoverRow(item: $0) }
                            }
                        }
                    }
                    // Room for a few running jobs, the latest five and one output peek before it scrolls.
                    .frame(maxHeight: 640)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 0) {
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
                .padding(.top, 8)
                .padding(.bottom, 2)
            }
            .padding(.top, 4)

            QuitRow()
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .padding(8)
        .frame(width: 360)
        .background(Theme.surface)
    }

    private func heading(_ title: String) -> some View {
        SidebarHeading(title: title)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func nextText(now: Date) -> String {
        guard let soonest = model.engine.scheduler.nextRuns.values.min() else { return model.engine.jobs.jobs.contains { $0.enabled && $0.startTriggers.contains { $0.source != nil } } ? "Waiting for success" : "Nothing scheduled" }
        return "Next \(ScheduleText.next(soonest, now: now, calendar: .current))"
    }

    private func showMainWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// "Quit Scheduler ⌘Q": the way out when the window is closed and only the menu bar icon is left.
struct QuitRow: View {
    @State private var hovering = false

    var body: some View {
        Button {
            NSApp.terminate(nil)
        } label: {
            HStack {
                Text("Quit Scheduler")
                Spacer()
                Text("⌘Q")
                    .foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(hovering ? Theme.popSelection : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut("q", modifiers: .command)
        .accessibilityLabel("Quit Scheduler")
    }
}

private final class OutputPeek {
    var id = ""
    var count = 0
    var parser = TerminalOutput()
    var lines = [TerminalOutput.Line]()

    func update(id: String, text: String) {
        if self.id != id || count > text.utf8.count {
            self.id = id
            count = 0
            parser = TerminalOutput()
            lines.removeAll()
        }
        guard text.utf8.count > count else { return }
        parser.feed(String(decoding: text.utf8.dropFirst(count), as: UTF8.self)) {
            lines.append(Array($0.prefix(256)))
            if lines.count > 6 { lines.removeFirst() }
        }
        count = text.utf8.count
    }
}

struct PopoverRow: View {
    @State private var peek = OutputPeek()
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: Activity.Item

    private var entry: JobEntry { item.entry }

    var body: some View {
        let status = model.engine.status(of: entry.id)
        let running = status == .running
        let latest = item.latest
        // The job picked in the window shows the end of its latest output here.
        let open = latest != nil && entry.id == model.selection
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
                            TimelineView(.periodic(from: latest?.start ?? .now, by: running ? 1 : 15)) { context in
                                Text(subtitle(now: context.date))
                                    .font(Theme.caption)
                                    .foregroundStyle(subtitleColor)
                                    .lineLimit(1)
                                    .monospacedDigit()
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
                VStack(alignment: .leading, spacing: 0) {
                    // One row per line, cut short rather than wrapped: this is a glance, not the full output.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(tail(of: latest).enumerated()), id: \.offset) { _, line in
                            Text(line)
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
        .help(model.engine.jobs.details(entry.job))
        .accessibilityElement(children: .contain)
    }

    /// "Running for 1m 12s · Nightly backup", "Failed at 03:00 · Nightly backup", "09:30 · Certificates".
    private func subtitle(now: Date) -> String {
        let group = entry.groupID.flatMap { model.engine.jobs.group($0)?.name }
        return [what(now: now), group].compactMap { $0 }.joined(separator: " · ")
    }

    private func what(now: Date) -> String {
        if entry.error != nil { return "File error · using last valid settings" }
        guard let latest = item.latest else {
            // Never run: say when it will.
            let summary = model.engine.jobs.summary(entry.job)
            if entry.job.run.isEmpty { return "No script chosen" }
            if entry.job.isManual { return summary }
            if !entry.job.enabled { return "\(summary) · paused" }
            guard let next = model.engine.scheduler.nextRuns[entry.id] else { return summary }
            return "\(summary) · next \(ScheduleText.nextShort(next, now: now, calendar: .current))"
        }
        let today = Calendar.current.isDate(latest.start, inSameDayAs: now)
        let when = ScheduleText.lastRan(latest.start, now: now, calendar: .current)
        switch latest.status {
        case .running: return "Running for \(ScheduleText.running(now.timeIntervalSince(latest.start)))"
        case .failed: return today ? "Failed at \(when)" : "Failed · \(when)"
        case .stopped: return today ? "Stopped at \(when)" : "Stopped · \(when)"
        case .succeeded: return when
        }
    }

    private var subtitleColor: Color {
        if entry.error != nil { return Theme.fail }
        switch item.latest?.status {
        case .running: return Theme.warningText
        case .failed: return Theme.fail
        default: return Theme.secondary
        }
    }

    /// The height of one line of the output peek: 1.55 times its 11 pt font.
    private static let peekLine: CGFloat = 11 * 1.55

    /// The last few lines of a run, as the output panel would show it.
    private func tail(of run: RunRecord) -> [AttributedString] {
        let command = entry.job.scriptURL.map { Job.abbreviate($0) } ?? entry.job.run
        peek.update(id: entry.id + "/" + run.id, text: model.engine.runs.output(of: run))
        var lines = ["$ \(command)".map { TerminalOutput.Glyph($0) }] + peek.lines
        if !peek.parser.line.isEmpty { lines.append(peek.parser.line) }
        if let footer = run.footer { lines.append(footer.map { TerminalOutput.Glyph($0) }) }
        let renderer = TerminalRenderer()
        return lines.suffix(run.status == .running ? 5 : 6).map { line in
            let value = renderer.styled(line.isEmpty ? [.init(" ")] : Array(line.prefix(256)))
            value.removeAttribute(.font, range: NSRange(location: 0, length: value.length))
            return AttributedString(value)
        }
    }
}
