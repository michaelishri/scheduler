import SchedulerControl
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
            if !model.isStarted {
                // Another copy of Scheduler still has the schedule; the question about it is on top.
                Color.clear
            } else if model.engine.jobs.entries.isEmpty, model.engine.jobs.groups.isEmpty {
                NoJobs()
                    .frame(maxHeight: .infinity)
            } else if let entry = model.selectedEntry {
                JobDetail(entry: entry)
            } else if let group = model.selectedGroup {
                GroupDetail(group: group)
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
        if let prompt = model.takeoverPrompt {
            TakeoverCard(prompt: prompt)
        } else if let entry = model.deleteCandidate {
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

    private func deleteMessage(_ entry: JobEntry) -> String {
        let unsaved = model.document(for: entry)?.isDirty == true ? " Unsaved edits to the script will be lost." : ""
        if entry.groupID != nil {
            return "This takes the job out of \(entry.fileName) and removes its run history. The script itself is not touched." + unsaved
        }
        return "This moves \(entry.fileName) to the Trash and removes the job’s run history. The script itself is not touched." + unsaved
    }

    private func deleteMessage(_ group: GroupEntry) -> String {
        let count = group.jobIDs.count
        let jobs = count == 0 ? "" : count == 1 ? " and removes the run history of its job" : " and removes the run history of its \(count) jobs"
        return "This moves \(group.fileName) to the Trash\(jobs). The scripts themselves are not touched."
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

/// The question asked when this app opens while a terminal version of Scheduler is running jobs.
/// The app takes the schedule over; this is about what happens to the jobs that are running.
struct TakeoverCard: View {
    @Environment(AppModel.self) private var model
    let prompt: TakeoverPrompt

    var body: some View {
        // Nothing to cancel to: the question has to be answered.
        DialogCard(title: title, message: message, cancel: {}) {
            switch prompt {
            case .busy:
                Button("Quit") { model.answerTakeover(.quit) }
                    .buttonStyle(OutlineButtonStyle(horizontal: 14))
                Button("Stop and take over") { model.answerTakeover(.stopNow) }
                    .buttonStyle(OutlineButtonStyle(horizontal: 14))
                Button("Wait") { model.answerTakeover(.wait) }
                    .buttonStyle(FilledButtonStyle())
                    .keyboardShortcut(.defaultAction)
            case .waiting:
                Button("Quit") { model.answerTakeover(.quit) }
                    .buttonStyle(OutlineButtonStyle(horizontal: 14))
                Button("Stop and take over") { model.answerTakeover(.stopNow) }
                    .buttonStyle(OutlineButtonStyle(horizontal: 14))
            case .unreachable:
                Button("Quit") { model.answerTakeover(.quit) }
                    .buttonStyle(OutlineButtonStyle(horizontal: 14))
                Button("Try again") { model.answerTakeover(.wait) }
                    .buttonStyle(FilledButtonStyle())
                    .keyboardShortcut(.defaultAction)
            case .failed:
                Button("Quit") { model.answerTakeover(.quit) }
                    .buttonStyle(FilledButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var title: String {
        switch prompt {
        case .busy(let running):
            running == 1 ? "A job is running in the terminal" : "\(running) jobs are running in the terminal"
        case .waiting(let running):
            running == 1 ? "Waiting for the job to finish" : "Waiting for \(running) jobs to finish"
        case .unreachable:
            "Another copy of Scheduler is not answering"
        case .failed:
            "Scheduler cannot take over the schedule"
        }
    }

    private var message: String {
        switch prompt {
        case .busy(let running):
            "The terminal version of Scheduler has the schedule, and this app takes it over. "
                + (running == 1 ? "Wait for its job to finish, or stop it now?" : "Wait for its jobs to finish, or stop them now?")
        case .waiting(let running):
            "This app takes the schedule over as soon as "
                + (running == 1 ? "the job in the terminal version has finished." : "the jobs in the terminal version have finished.")
        case .unreachable:
            "It has the schedule, so this app cannot run the jobs. If it is stuck, quit it and try again."
        case .failed(let why):
            why
        }
    }
}
