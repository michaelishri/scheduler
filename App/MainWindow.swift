import SchedulerCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            // 240 with its dividing line, as in the design.
            Sidebar()
                .frame(width: 239)
            Rectangle()
                .fill(Theme.divider)
                .frame(width: 1)
            Group {
                if model.engine.jobs.entries.isEmpty {
                    NoJobs()
                } else if let entry = model.selectedEntry {
                    JobDetail(entry: entry)
                } else {
                    Text("Pick a job in the sidebar.")
                        .foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .overlay {
            if let entry = model.deleteCandidate {
                DialogCard(
                    title: "Delete “\(entry.job.name)”?",
                    message: "This moves \(entry.fileName) to the Trash and removes the job’s run history. The script itself is not touched."
                        + (model.document(for: entry)?.isDirty == true ? " Unsaved edits to the script will be lost." : ""),
                    cancel: { model.deleteCandidate = nil }
                ) {
                    Button("Cancel") { model.deleteCandidate = nil }
                        .buttonStyle(OutlineButtonStyle(horizontal: 14))
                        .keyboardShortcut(.cancelAction)
                    Button("Delete job") {
                        model.deleteCandidate = nil
                        model.delete(entry)
                    }
                    .buttonStyle(FilledButtonStyle(color: Theme.failFill))
                }
            } else if let message = model.alertMessage {
                DialogCard(title: "Scheduler", message: message, cancel: { model.alertMessage = nil }) {
                    Button("OK") { model.alertMessage = nil }
                        .buttonStyle(FilledButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 860, minHeight: 600)
        .background(WindowChrome())
    }
}

struct NoJobs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Text("No jobs yet")
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.2)
                .line(20)
            Text("Add a job to run a script at a set time or every few minutes.")
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .paragraph()
                .frame(maxWidth: 320)
            Button("New job") { model.newJob() }
                .buttonStyle(FilledButtonStyle())
        }
        .padding(24)
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = model.engine.jobs.entries
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window's close, minimise and zoom buttons.
            Color.clear.frame(height: 36)

            HStack {
                Text("JOBS")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.44)
                    .foregroundStyle(Theme.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.newJob()
                } label: {
                    Glyph(.plus)
                        .foregroundStyle(Theme.text)
                        .frame(width: 24, height: 24)
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New job")
                .help("New job")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(entries) { entry in
                        JobRow(
                            entry: entry, status: model.engine.status(of: entry.id),
                            selected: entry.id == model.selection
                        ) {
                            model.selection = entry.id
                        }
                        .contextMenu { JobMenuItems(model: model, entry: entry) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                guard let index = entries.firstIndex(where: { $0.id == model.selection }) else { return }
                switch direction {
                case .up where index > 0: model.selection = entries[index - 1].id
                case .down where index < entries.count - 1: model.selection = entries[index + 1].id
                default: break
                }
            }

            Rectangle()
                .fill(Theme.divider)
                .frame(height: 1)
            HStack(spacing: 12) {
                Text("Show menu bar icon")
                Spacer()
                Switch(label: "Show menu bar icon", isOn: Bindable(model.settings).showMenuBarIcon)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .help("Show Scheduler in the menu bar, for a quick look at every job")
        }
        .background(Theme.sidebar)
    }
}

struct JobRow: View {
    let entry: JobEntry
    let status: JobStatus
    let selected: Bool
    let select: () -> Void

    @State private var hovering = false

    private var subtitle: String {
        if entry.error != nil, !entry.hasValidSettings { return "Cannot run until the file is fixed" }
        if entry.job.run.isEmpty { return "No script chosen" }
        return ScheduleText.summary(entry.job.schedule)
    }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                StatusDot(status: status)
                    .padding(.bottom, 1)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.job.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .line()
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .line(12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !status.badge.isEmpty {
                    Text(status.badge)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(status.color)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                selected ? Theme.selection : hovering ? Theme.selection.opacity(0.45) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.job.name), \(subtitle), \(status.spoken)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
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
