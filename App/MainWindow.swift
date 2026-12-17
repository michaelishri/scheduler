import SchedulerCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            Group {
                if model.engine.jobs.entries.isEmpty {
                    NoJobs()
                } else if let entry = model.selectedEntry {
                    JobDetail(entry: entry)
                } else {
                    ContentUnavailableView("No job selected", systemImage: "clock", description: Text("Pick a job in the sidebar."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 560)
        .alert(
            Text("Delete “\(model.deleteCandidate?.job.name ?? "")”?"),
            isPresented: Binding(get: { model.deleteCandidate != nil }, set: { if !$0 { model.deleteCandidate = nil } }),
            presenting: model.deleteCandidate
        ) { entry in
            Button("Delete job", role: .destructive) { model.delete(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("This moves \(entry.fileName) to the Trash and removes the job’s run history. The script itself is not touched."
                + (model.document(for: entry)?.isDirty == true ? " Unsaved edits to the script will be lost." : ""))
        }
        .alert(
            "Scheduler",
            isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }
}

struct NoJobs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("No jobs yet", systemImage: "clock.badge.checkmark")
        } description: {
            Text("Add a job to run a script at a set time or every few minutes.")
        } actions: {
            Button("New job") { model.newJob() }
                .buttonStyle(.borderedProminent)
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section("Jobs") {
                ForEach(model.engine.jobs.entries) { entry in
                    JobRow(entry: entry, status: model.engine.status(of: entry.id))
                        .tag(entry.id)
                        .contextMenu { JobMenuItems(model: model, entry: entry) }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                Button {
                    model.newJob()
                } label: {
                    Label("New job", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                Toggle("Show menu bar icon", isOn: Bindable(model.settings).showMenuBarIcon)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .help("Show Scheduler in the menu bar, for a quick look at every job")
            }
        }
    }
}

struct JobRow: View {
    let entry: JobEntry
    let status: JobStatus

    private var subtitle: String {
        if entry.error != nil, !entry.hasValidSettings { return "Cannot run until the file is fixed" }
        if entry.job.run.isEmpty { return "No script chosen" }
        return ScheduleText.summary(entry.job.schedule)
    }

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: status)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.job.name)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !status.badge.isEmpty {
                Badge(text: status.badge, color: status.color)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.job.name), \(subtitle), \(status.spoken)")
    }
}

/// The actions for one job, shared by the sidebar's context menu and the Job menu.
struct JobMenuItems: View {
    let model: AppModel
    let entry: JobEntry

    var body: some View {
        if model.engine.isRunning(entry.id) {
            Button("Stop") { model.stop(entry.id) }
        } else {
            Button("Run now") { model.runNow(entry.id) }
                .disabled(!entry.hasValidSettings || entry.job.scriptURL == nil)
        }
        Button(entry.job.enabled ? "Pause" : "Resume") { model.setEnabled(entry.id, !entry.job.enabled) }
            .disabled(entry.error != nil)
        Divider()
        Button("Reveal script") { model.revealScript(entry) }
        Button("Reveal job file") { model.revealJobFile(entry) }
        Divider()
        Button("Delete job…", role: .destructive) { model.deleteCandidate = entry }
    }
}
