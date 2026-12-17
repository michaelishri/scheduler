import SchedulerCore
import SwiftUI

struct JobDetail: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        @Bindable var model = model
        let running = model.engine.isRunning(entry.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Picker("View", selection: $model.tab) {
                    ForEach(DetailTab.allCases) { tab in
                        // A dot marks a script with unsaved edits.
                        Text(tab == .script && model.document(for: entry)?.isDirty == true ? "Script •" : tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                ScheduleLine(entry: entry)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if entry.error != nil {
                FileErrorBanner(entry: entry)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
            Divider()

            Group {
                switch model.tab {
                case .runs: RunsTab(entry: entry)
                case .output: OutputPanel(entry: entry, large: true).padding(20)
                case .script: ScriptTab(entry: entry).id(entry.job.run)
                case .configuration: ConfigurationTab(entry: entry).id(entry.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle(entry.job.name)
        .navigationSubtitle(entry.job.scriptURL.map { Job.abbreviate($0) } ?? "No script chosen")
        .toolbar {
            ToolbarItem {
                Button("Reveal script", systemImage: "folder") { model.revealScript(entry) }
                    .help("Show the script in Finder")
            }
            ToolbarItem(placement: .primaryAction) {
                if running {
                    Button("Stop", systemImage: "stop.fill") { model.stop(entry.id) }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .help("Stop this run and everything the script started")
                } else {
                    Button("Run now", systemImage: "play.fill") { model.runNow(entry.id) }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.borderedProminent)
                        .disabled(!entry.hasValidSettings || entry.job.scriptURL == nil)
                        .help("Run the script now")
                }
            }
        }
    }
}

/// "Every 15 min · Next run in 6 min"
struct ScheduleLine: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            Text(text(now: context.date))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func text(now: Date) -> String {
        let summary = ScheduleText.summary(entry.job.schedule)
        if !entry.job.enabled { return "\(summary) · Paused" }
        if entry.job.run.isEmpty { return "\(summary) · Waiting for a script" }
        guard let next = model.engine.scheduler.nextRuns[entry.id] else { return summary }
        return "\(summary) · Next run \(ScheduleText.next(next, now: now, calendar: .current))"
    }
}

struct FileErrorBanner: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    private var detail: String {
        let problem = entry.error?.description ?? ""
        if entry.hasValidSettings {
            return "\(problem) Scheduler is still using the last valid settings: \(ScheduleText.summary(entry.job.schedule))."
        }
        return "\(problem) This job cannot run until the file is fixed."
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.fileName) has an error")
                    .font(.headline)
                // No fixed vertical size here: it would make the window's minimum height enormous.
                Text(detail)
                    .font(.callout)
                    .lineLimit(3)
            }
            Spacer(minLength: 12)
            Button(model.externalEditorLabel) { model.openInEditor(model.engine.jobs.fileURL(for: entry.id)) }
                .fixedSize()
            if entry.hasValidSettings {
                Button("Restore last valid file") { model.restoreLastValid(entry.id) }
                    .fixedSize()
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
    }
}
