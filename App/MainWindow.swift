import SchedulerCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    /// The window's width, which the sidebar's widest depends on. Measured from outside the layout,
    /// so the panes sit in the window exactly as they did before the sidebar could be resized.
    @State private var windowWidth: Double = 1020

    var body: some View {
        // 256 with its dividing line, as in the design, until its edge is dragged.
        let width = AppSettings.sidebarWidth(wanted: model.settings.sidebarWidth, window: windowWidth)
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: width - 1)
            SidebarDivider(shown: width, window: windowWidth)
                // Its grab strip reaches a little over the panes on both sides.
                .zIndex(1)
            detail
                .environment(\.paneWidth, windowWidth - width)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .overlay { dialog }
        .ignoresSafeArea()
        .frame(minWidth: 880, minHeight: 600)
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { windowWidth = $0 }
        .background(WindowChrome())
    }

    private var detail: some View {
        Group {
            if model.engine.jobs.entries.isEmpty, model.engine.jobs.groups.isEmpty {
                NoJobs()
                    .frame(maxHeight: .infinity)
            } else if let entry = model.selectedEntry {
                JobDetail(entry: entry)
            } else if let group = model.selectedGroup {
                GroupDetail(group: group).id(group.id)
            } else {
                Text("Pick a job or a group in the sidebar.")
                    .foregroundStyle(Theme.secondary)
                    .frame(maxHeight: .infinity)
            }
        }
        // Never taller than the window: a screen that needs more room than there is loses its
        // bottom edge, and does not push the sidebar and its own heading out of place.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Theme.surface)
    }

    /// The question in front of the window, if one is waiting for an answer.
    @ViewBuilder private var dialog: some View {
        @Bindable var model = model
        if let entry = model.deleteCandidate {
            DialogCard(
                title: "Delete “\(entry.job.name)”?",
                message: deleteMessage(entry),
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
        } else if let group = model.deleteGroupCandidate {
            DialogCard(
                title: "Delete “\(group.name)”?",
                message: deleteMessage(group),
                cancel: { model.deleteGroupCandidate = nil }
            ) {
                Button("Cancel") { model.deleteGroupCandidate = nil }
                    .buttonStyle(OutlineButtonStyle(horizontal: 14))
                    .keyboardShortcut(.cancelAction)
                Button("Delete group") {
                    model.deleteGroupCandidate = nil
                    model.deleteGroup(group)
                }
                .buttonStyle(FilledButtonStyle(color: Theme.failFill))
            }
        } else if let prompt = model.namePrompt {
            NameCard(
                title: prompt.title, confirm: prompt.confirm,
                text: Binding(get: { model.namePrompt?.text ?? "" }, set: { model.namePrompt?.text = $0 }),
                cancel: { model.namePrompt = nil },
                commit: { model.commitNamePrompt() }
            )
        } else if let message = model.alertMessage {
            DialogCard(title: "Scheduler", message: message, cancel: { model.alertMessage = nil }) {
                Button("OK") { model.alertMessage = nil }
                    .buttonStyle(FilledButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func affected(_ ids: Set<String>) -> String {
        let names = model.engine.jobs.dependents(of: ids).map(\.name)
        return names.isEmpty ? "" : " This also removes linked start triggers from \(names.joined(separator: ", "))."
    }

    private func deleteMessage(_ entry: JobEntry) -> String {
        let unsaved = model.document(for: entry)?.isDirty == true ? " Unsaved edits to the script will be lost." : ""
        if entry.groupID != nil {
            return "This takes the job out of \(entry.fileName) and removes its run history. The script itself is not touched." + unsaved + affected([entry.id])
        }
        return "This moves \(entry.fileName) to the Trash and removes the job’s run history. The script itself is not touched." + unsaved + affected([entry.id])
    }

    private func deleteMessage(_ group: GroupEntry) -> String {
        let count = group.jobIDs.count
        let jobs = count == 0 ? "" : count == 1 ? " and removes the run history of its job" : " and removes the run history of its \(count) jobs"
        return "This moves \(group.fileName) to the Trash\(jobs). The scripts themselves are not touched." + affected(Set(group.jobIDs))
    }
}

extension EnvironmentValues {
    /// How wide the main pane is, for the screens that drop a column when it gets narrow.
    @Entry var paneWidth: CGFloat = 764
}

/// The line between the sidebar and the main pane. Dragging it changes the sidebar's width, between
/// its narrowest and 40% of the window; a double-click puts it back as designed.
struct SidebarDivider: View {
    @Environment(AppModel.self) private var model
    /// The sidebar's width on screen now, with this line, and the window's.
    let shown: Double
    let window: Double
    /// The width when the drag began.
    @State private var start: Double?

    /// How far one press of an arrow key moves it, for VoiceOver.
    private static let step: Double = 16

    var body: some View {
        Rectangle()
            .fill(Theme.divider)
            .frame(width: 1)
            .overlay {
                RowHandle(
                    name: "divider", sideways: true,
                    onDoubleClick: { model.settings.sidebarWidth = AppSettings.defaultSidebarWidth },
                    onChanged: { travel in
                        let from = start ?? shown
                        start = from
                        set(from + travel)
                    },
                    onEnded: { _ in start = nil }
                )
                .frame(width: 9)
                .help("Drag to resize the sidebar. Double-click to reset it.")
            }
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(shown)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: set(shown + Self.step)
                case .decrement: set(shown - Self.step)
                @unknown default: break
                }
            }
    }

    /// Keeps what is stored within the limits, so dragging back takes hold at once.
    private func set(_ width: Double) {
        let held = AppSettings.sidebarWidth(wanted: width, window: window)
        if held != model.settings.sidebarWidth { model.settings.sidebarWidth = held }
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
            Text("Add a job to run a script at a set time, every few minutes, or only when you start it.")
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
