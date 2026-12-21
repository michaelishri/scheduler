import SchedulerCore
import SwiftUI

struct JobDetail: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    /// Runs, Output, Script, Configuration.
    private var tabs: some View {
        @Bindable var model = model
        return SegmentedTrack(items: DetailTab.allCases, selection: $model.tab) { tab in
            HStack(spacing: 6) {
                Text(tab.rawValue)
                if tab == .script, model.document(for: entry)?.isDirty == true {
                    // A dot marks a script with unsaved edits.
                    Circle()
                        .fill(Theme.run)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("unsaved edits")
                }
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        let running = model.engine.isRunning(entry.id)
        VStack(alignment: .leading, spacing: 0) {
            // The group the job is in, its title and script path, and the main action.
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    if let group = entry.groupID.flatMap({ model.engine.jobs.group($0) }) {
                        GroupCrumb(group: group, jobID: entry.id)
                    }
                    HStack {
                        Text(entry.job.name)
                            .font(.system(size: 20, weight: .bold))
                            .tracking(-0.2)
                            .lineLimit(1)
                            .frame(height: 28)
                            .accessibilityAddTraits(.isHeader)
                        DescriptionInfo(text: entry.job.description)
                    }
                    Text(entry.job.scriptURL.map { Job.abbreviate($0) } ?? "No script chosen")
                        .font(Theme.mono())
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .line(12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if running {
                        Button {
                            model.stop(entry.id)
                        } label: {
                            HStack(spacing: 7) {
                                Glyph(.stop)
                                Text("Stop")
                            }
                        }
                        .buttonStyle(FilledButtonStyle(color: Theme.failFill, minWidth: 98, leading: 11))
                        .help("Stop this run and everything the script started")
                    } else {
                        Button {
                            model.runNow(entry.id)
                        } label: {
                            HStack(spacing: 7) {
                                Glyph(.play)
                                Text("Run now")
                            }
                        }
                        .buttonStyle(FilledButtonStyle(minWidth: 98, leading: 11))
                        .disabled(!entry.hasValidSettings || entry.job.scriptURL == nil)
                        .help("Run the script now")
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            // The tabs, with the schedule in words beside them, or under them when the pane is too
            // narrow for both on one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    tabs
                    ScheduleLine(entry: entry)
                }
                VStack(alignment: .leading, spacing: 8) {
                    tabs
                    HStack(spacing: 16) {
                        ScheduleLine(entry: entry)
                    }
                    .padding(.leading, 6)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 8)
            .background(Theme.band, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 24)

            if entry.error != nil {
                FileErrorBanner(entry: entry)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }

            Group {
                switch model.tab {
                case .runs: RunsTab(entry: entry)
                case .output: OutputTab(entry: entry)
                case .script: ScriptTab(entry: entry).id(entry.job.run)
                case .configuration: ConfigurationTab(entry: entry).id(entry.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// The way back from a job to its group: a folder, the group's name and the job's place in it.
struct GroupCrumb: View {
    @Environment(AppModel.self) private var model
    let group: GroupEntry
    let jobID: String

    private var text: String {
        guard let index = group.jobIDs.firstIndex(of: jobID) else { return group.name }
        return "\(group.name) · \(index + 1) of \(group.jobIDs.count)"
    }

    var body: some View {
        Button {
            model.groupSelection = group.id
        } label: {
            HStack(spacing: 6) {
                Glyph(.folder, scale: 14.0 / 16.0)
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .line(12)
            }
            .foregroundStyle(Theme.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(text). Show the group")
        .help("Show \(group.name)")
    }
}

/// "Every 15 min" and, at the far end, "Next run in 6 min".
struct ScheduleLine: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        Text(model.engine.jobs.summary(entry.job))
            .help(model.engine.jobs.details(entry.job))
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
        Spacer(minLength: 8)
        TimelineView(.periodic(from: .now, by: 15)) { context in
            Text(next(now: context.date))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
        }
    }

    private func next(now: Date) -> String {
        if entry.job.isManual { return "Runs only when started" }
        if !entry.job.enabled { return "Next run paused" }
        if entry.job.run.isEmpty { return "Waiting for a script" }
        guard let next = model.engine.scheduler.nextRuns[entry.id] else {
            return entry.job.startTriggers.contains { $0.source != nil } ? "Waiting for success" : "Not scheduled"
        }
        return "Next run \(ScheduleText.next(next, now: now, calendar: .current))"
    }
}

struct FileErrorBanner: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    private var detail: String {
        let problem = entry.error?.description ?? ""
        if entry.hasValidSettings {
            return "\(problem) Scheduler is still using the last valid settings: \(model.engine.jobs.summary(entry.job))."
        }
        return "\(problem) This job cannot run until the file is fixed."
    }

    var body: some View {
        Banner(kind: .error, title: "\(entry.fileName) has an error", detail: detail) {
            if entry.hasValidSettings {
                Button("Restore last valid file") { model.restoreLastValid(entry.id) }
                    .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder))
            }
            Button(model.externalEditorLabel) { model.openInEditor(model.engine.jobs.fileURL(for: entry.id)) }
                .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder))
        }
    }
}
