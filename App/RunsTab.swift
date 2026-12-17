import SchedulerCore
import SwiftUI

struct RunsTab: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        let runs = model.runs(of: entry.id)
        if runs.isEmpty {
            ContentUnavailableView(
                "No runs yet", systemImage: "clock.arrow.circlepath",
                description: Text("Runs appear here when the job's time comes, or when you choose Run now.")
            )
        } else {
            GeometryReader { area in
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Runs").font(.headline)
                            Text("Pick a run to read its output.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Table(runs, selection: Binding(
                            get: { model.shownRun(of: entry.id)?.id },
                            set: { model.pick(run: $0, of: entry.id) }
                        )) {
                            TableColumn("Started") { run in
                                Text(ScheduleText.started(run.start, now: .now, calendar: .current))
                            }
                            TableColumn("Trigger") { run in
                                Text(run.triggerText)
                            }
                            .width(min: 70, ideal: 90, max: 120)
                            TableColumn("Duration") { run in
                                if run.status == .running {
                                    ElapsedText(start: run.start)
                                } else {
                                    Text(run.duration.map { ScheduleText.duration($0) } ?? "–")
                                        .monospacedDigit()
                                }
                            }
                            .width(min: 70, ideal: 90, max: 120)
                            TableColumn("Result") { run in
                                HStack(spacing: 6) {
                                    Circle().fill(run.status.color).frame(width: 7, height: 7)
                                        .accessibilityHidden(true)
                                    Text(run.resultText)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    }
                    OutputPanel(entry: entry, large: false)
                        .frame(height: max(170, area.size.height * 0.42))
                }
                .padding(20)
            }
        }
    }
}

/// A run's output with its controls. Small under the runs table, large on the Output tab.
struct OutputPanel: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry
    let large: Bool

    var body: some View {
        @Bindable var model = model
        let run = model.shownRun(of: entry.id)
        let live = model.isLive(run)
        let text = run.map { model.engine.runs.output(of: $0) } ?? ""
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if large {
                    ControlGroup {
                        Button("Older run", systemImage: "chevron.left") { model.step(entry.id, older: true) }
                            .disabled(!model.canStep(entry.id, older: true))
                        Button("Newer run", systemImage: "chevron.right") { model.step(entry.id, older: false) }
                            .disabled(!model.canStep(entry.id, older: false))
                    }
                    .labelStyle(.iconOnly)
                    .fixedSize()
                } else {
                    Text("Output").font(.headline)
                }
                if let run {
                    RunLine(run: run, showResult: large)
                } else {
                    Text("No runs yet").foregroundStyle(.secondary)
                }
                if live {
                    Badge(text: "Live", color: .blue)
                }
                Spacer()
                if live {
                    Toggle("Follow output", isOn: $model.follow)
                        .toggleStyle(.checkbox)
                        .help("Keep the newest output in view. Scrolling up turns this off.")
                }
                if large {
                    Button("Copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    .disabled(text.isEmpty)
                    .help("Copy this run's output")
                } else {
                    Button("Larger view", systemImage: "arrow.up.left.and.arrow.down.right") { model.tab = .output }
                        .labelStyle(.iconOnly)
                        .help("Open this output in the Output tab")
                }
            }
            LogView(text: text, isLive: live, follow: $model.follow)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .overlay {
                    if text.isEmpty {
                        Text(run == nil ? "Nothing to show yet." : live ? "Waiting for output…" : "This run printed nothing.")
                            .foregroundStyle(.secondary)
                    }
                }
        }
    }
}

/// "Today 14:30 · Manual · 0:12" while live, "… · Succeeded · 0.4s" afterwards.
struct RunLine: View {
    let run: RunRecord
    let showResult: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text("\(ScheduleText.started(run.start, now: .now, calendar: .current)) · \(run.triggerText)")
            if run.status == .running {
                Text("·")
                ElapsedText(start: run.start)
            } else if showResult {
                Text("·")
                Text(run.resultText).foregroundStyle(run.status.color)
                if let duration = run.duration {
                    Text("· \(ScheduleText.duration(duration))")
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
