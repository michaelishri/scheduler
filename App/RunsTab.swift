import SchedulerCore
import SwiftUI

struct RunsTab: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        @Bindable var model = model
        let run = model.shownRun(of: entry.id)
        let live = model.isLive(run)
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Runs")
                        .font(Theme.heading)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("Pick a run to read its output.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                }
                // The two sizes of text share a baseline, which makes the row a little taller than one line.
                .frame(height: 18.8)
                RunsTable(entry: entry)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("Output")
                        .font(Theme.heading)
                        .accessibilityAddTraits(.isHeader)
                    if live { LivePill() }
                    Spacer()
                    if live { FollowToggle(follow: $model.follow) }
                    if let run {
                        RunMeta(run: run, withDuration: live)
                            .foregroundStyle(Theme.secondary)
                    }
                    Button { model.tab = .output } label: { Glyph(.expand) }
                        .buttonStyle(IconButtonStyle())
                        .accessibilityLabel("Larger view")
                        .help("Open this output in the Output tab")
                }
                TerminalPanel(entry: entry, run: run, large: false)
                    // Low enough that the smallest window still holds the runs above it.
                    .frame(minHeight: 120)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
    }
}

/// The Output tab: one run's output with room to read it.
struct OutputTab: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        @Bindable var model = model
        let run = model.shownRun(of: entry.id)
        let live = model.isLive(run)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button { model.step(entry.id, older: true) } label: { Glyph(.chevronLeft) }
                        .buttonStyle(IconButtonStyle())
                        .disabled(!model.canStep(entry.id, older: true))
                        .accessibilityLabel("Older run")
                        .help("Older run")
                    Button { model.step(entry.id, older: false) } label: { Glyph(.chevronRight) }
                        .buttonStyle(IconButtonStyle())
                        .disabled(!model.canStep(entry.id, older: false))
                        .accessibilityLabel("Newer run")
                        .help("Newer run")
                }
                if let run {
                    RunMeta(run: run, withDuration: true)
                        .font(Theme.heading)
                    if !live {
                        Text(run.status.label)
                            .font(Theme.heading)
                            .foregroundStyle(run.status.color)
                    }
                } else {
                    Text("No runs yet")
                        .font(Theme.heading)
                }
                if live { LivePill() }
                Spacer()
                if live { FollowToggle(follow: $model.follow) }
                Button {
                    guard let run else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(TerminalOutput.clean(model.engine.runs.output(of: run)), forType: .string)
                } label: {
                    Glyph(.copy)
                }
                .buttonStyle(IconButtonStyle())
                .disabled(run == nil)
                .accessibilityLabel("Copy output")
                .help("Copy this run's output")
            }
            TerminalPanel(entry: entry, run: run, large: true)
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
    }
}

/// The table of a job's runs. The picked run is marked with a filled pill.
struct RunsTable: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    private static let shares: [CGFloat] = [0.38, 0.22, 0.18, 0.22]
    /// A row and the line under it.
    private static let rowHeight: CGFloat = 39.2

    var body: some View {
        let runs = model.runs(of: entry.id)
        let shown = model.shownRun(of: entry.id)?.id
        VStack(spacing: 0) {
            Columns(shares: Self.shares) {
                ForEach(["Started", "Trigger", "Duration", "Result"], id: \.self) { title in
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .line(11)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Theme.cardHeader)
            Rectangle().fill(Theme.cardBorder).frame(height: 1)

            if runs.isEmpty {
                Text("No runs yet")
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(runs) { run in
                            RunRow(run: run, selected: run.id == shown, shares: Self.shares) {
                                model.pick(run: run.id, of: entry.id)
                            }
                            Rectangle()
                                .fill(run.id != runs.last?.id ? Theme.rowLine : Color.clear)
                                .frame(height: 1)
                        }
                    }
                }
                // Five runs show at once; older ones scroll. A short window shows fewer, down to two.
                .frame(
                    minHeight: CGFloat(min(runs.count, 2)) * Self.rowHeight,
                    idealHeight: CGFloat(min(runs.count, 5)) * Self.rowHeight,
                    maxHeight: CGFloat(min(runs.count, 5)) * Self.rowHeight
                )
            }
        }
        // The border sits around the rows, not over them.
        .padding(1)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder))
    }
}

struct RunRow: View {
    let run: RunRecord
    let selected: Bool
    let shares: [CGFloat]
    let pick: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            Columns(shares: shares) {
                Text(ScheduleText.started(run.start, now: .now, calendar: .current))
                    .foregroundStyle(selected ? Color.white : Theme.text)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 26.2)
                    .background(
                        selected ? Theme.accent : hovering ? Theme.pressed : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(run.triggerText)
                    .help(run.triggerText)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if run.status == .running {
                        ElapsedText(start: run.start)
                    } else {
                        Text(run.duration.map { ScheduleText.duration($0) } ?? "–")
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(run.status.label)
                    .fontWeight(.semibold)
                    .foregroundStyle(run.status.color)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 38.2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// "Today 14:30 · Schedule", and the time taken when asked for.
struct RunMeta: View {
    let run: RunRecord
    let withDuration: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text("\(ScheduleText.started(run.start, now: .now, calendar: .current)) · \(run.triggerText)")
            if withDuration {
                if run.status == .running {
                    Text("·")
                    ElapsedText(start: run.start)
                } else if let duration = run.duration {
                    Text("· \(ScheduleText.duration(duration))")
                }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}

struct FollowToggle: View {
    @Binding var follow: Bool

    var body: some View {
        Checkbox(label: "Follow output", isOn: $follow)
            .help("Keep the newest output in view. Scrolling up turns this off.")
    }
}

/// The dark panel that shows a run: the command, what it printed and how it ended.
struct TerminalPanel: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry
    let run: RunRecord?
    let large: Bool

    var body: some View {
        @Bindable var model = model
        let live = model.isLive(run)
        let command = entry.job.scriptURL.map { Job.abbreviate($0) } ?? entry.job.run
        let heading = run == nil ? "No runs yet. Press Run now to try this job." : "$ \(command)\n"
        LogView(identity: entry.id + "/" + (run?.id ?? "") + heading, command: heading,
                text: run.map { model.engine.runs.output(of: $0) } ?? "", footer: run?.footer,
                searchable: large && run != nil, isLive: live, follow: $model.follow, inset: large ? NSSize(width: 13, height: 16) : NSSize(width: 11, height: 14))
            .background(Theme.terminal)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.terminalBorder))
    }
}
