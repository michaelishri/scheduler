import AppKit
import SchedulerControl
import SchedulerCore
import SwiftUI

@main
struct SchedulerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    /// The same stored preference `AppSettings.showMenuBarIcon` reads and writes. A scene only follows
    /// a preference it holds itself, and macOS writes this one too when the icon is dragged off the menu bar.
    @AppStorage(AppSettings.menuBarIconKey, store: AppModel.defaults) private var showMenuBarIcon = true

    var body: some Scene {
        Window("Scheduler", id: "main") {
            MainWindow()
                .environment(model)
        }
        // The design has no title bar: the sidebar runs to the top edge, behind the window's buttons.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 790)
        .commands { SchedulerCommands(model: model) }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarPopover()
                .environment(model)
        } label: {
            Image(nsImage: Glyph.menuBarImage(running: !model.engine.runner.running.isEmpty))
                .accessibilityLabel(model.engine.runner.running.isEmpty ? "Scheduler" : "Scheduler, a job is running")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct SchedulerCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Job") { model.newJob() }
                .keyboardShortcut("n")
                .disabled(!model.isStarted)
            if let group = model.contextGroup, group.hasValidSettings {
                Button("New Job in “\(group.name)”") { model.newJob(in: group.id) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
            }
            Button("New Group…") { model.askForNewGroup() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!model.isStarted)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Script") { model.currentDocument.map { model.save($0) } }
                .keyboardShortcut("s")
                .disabled(model.tab != .script || model.currentDocument?.canSave != true)
            Button("Revert Script") { model.currentDocument?.revert() }
                .disabled(model.tab != .script || model.currentDocument?.canRevert != true)
        }
        CommandMenu("Job") {
            let entry = model.selectedEntry
            let running = entry.map { model.engine.isRunning($0.id) } ?? false
            let valid = entry?.hasValidSettings == true
            Button("Run Now") { entry.map { model.runNow($0.id) } }
                .keyboardShortcut("r")
                .disabled(!valid || entry?.job.scriptURL == nil || running)
            Button("Stop") { entry.map { model.stop($0.id) } }
                .keyboardShortcut(".")
                .disabled(!running)
            Divider()
            // Pausing stops a job's own schedule; a job with no schedule has nothing to pause.
            Button(entry?.job.enabled == false ? "Resume" : "Pause") {
                entry.map { model.setEnabled($0.id, !$0.job.enabled) }
            }
            .disabled(entry == nil || entry?.error != nil || entry?.job.isManual == true)
            Divider()
            Button("Reveal Script in Finder") { entry.map { model.revealScript($0) } }
                .disabled(entry?.job.scriptURL == nil)
            Button("Open Script in Editor") { entry.map { model.openScriptInEditor($0) } }
                .disabled(entry?.job.scriptURL == nil)
            Divider()
            Menu("Move to Group") {
                ForEach(model.engine.jobs.groups.filter { $0.id != entry?.groupID }) { group in
                    Button(group.name) { entry.map { model.move($0.id, toGroup: group.id) } }
                        .disabled(!group.hasValidSettings)
                }
                if model.engine.jobs.groups.contains(where: { $0.id != entry?.groupID }) { Divider() }
                Button("New Group…") { entry.map { model.askForNewGroup(moving: $0.id) } }
            }
            .disabled(!valid || running)
            Button("Remove from Group") { entry.map { model.removeFromGroup($0.id) } }
                .disabled(!valid || running || entry?.groupID == nil)
            Divider()
            Button("Rename…") { entry.map { model.askToRename(job: $0) } }
                .disabled(!valid)
            Button("Delete Job…") { model.deleteCandidate = entry }
                .keyboardShortcut(.delete)
                .disabled(entry == nil)
        }
        CommandMenu("Group") {
            let group = model.contextGroup
            let running = group.map { model.engine.isRunningGroup($0.id) } ?? false
            let valid = group?.hasValidSettings == true
            Button("Run All in Order") { group.map { model.runGroup($0.id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!valid || group?.jobIDs.isEmpty != false || running)
            Button("Run All Together") { group.map { model.runGroup($0.id, mode: .together) } }
                .keyboardShortcut("r", modifiers: [.command, .shift, .option])
                .disabled(!valid || group?.jobIDs.isEmpty != false || running)
            Button("Stop") { group.map { model.stopGroup($0.id) } }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(!running)
            Divider()
            Button("Show Group") { model.groupSelection = group?.id }
                .disabled(group == nil || model.groupSelection != nil)
            Button("Reveal File in Finder") { group.map { model.revealFile($0.id) } }
                .disabled(group == nil)
            Button("Open File in Editor") { group.map { model.openInEditor(model.engine.jobs.fileURL(for: $0.id)) } }
                .disabled(group == nil)
            Divider()
            Button("Rename…") { group.map { model.askToRename(group: $0) } }
                .disabled(!valid)
            Button("Delete Group…") { model.deleteGroupCandidate = group }
                .disabled(group == nil)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set when the app should quit without asking about running jobs.
    var quitWithoutAsking = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        #if DEBUG
        Walkthrough.prepare(model: model)
        #endif
        // Only one copy of Scheduler runs the jobs. Almost always that is this app, at once.
        if model.lock.acquire(as: OwnerLock.app) {
            finishLaunching()
            return
        }
        // Otherwise a terminal version has them, and hands them over; or this app was opened twice.
        Task { @MainActor in
            if await model.takeOver() {
                finishLaunching()
            } else {
                quitWithoutAsking = true
                NSApp.terminate(nil)
            }
        }
    }

    private func finishLaunching() {
        let model = AppModel.shared
        model.start()

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(clockChanged), name: .NSSystemClockDidChange, object: nil)
        center.addObserver(self, selector: #selector(clockChanged), name: .NSSystemTimeZoneDidChange, object: nil)
        #if DEBUG
        Walkthrough.runIfRequested(model: model, delegate: self)
        #endif
    }

    @objc private func didWake() { AppModel.shared.engine.systemDidWake() }

    @objc private func clockChanged() { AppModel.shared.engine.clockDidChange() }

    /// Coming back to the app: pick up anything that changed on disk meanwhile.
    func applicationDidBecomeActive(_ notification: Notification) {
        AppModel.shared.refreshFromDisk()
    }

    /// Closing the window leaves the app, and so the schedule, running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        // Before this app has the schedule there is nothing of its own to lose.
        guard !quitWithoutAsking, model.isStarted else { return .terminateNow }
        let unsaved = model.unsavedDocuments
        if !unsaved.isEmpty {
            let alert = NSAlert()
            let names = unsaved.map(\.url.lastPathComponent).sorted().joined(separator: ", ")
            alert.messageText = unsaved.count == 1 ? "Save the edits to \(names)?" : "Save the edits to \(unsaved.count) scripts?"
            alert.informativeText = unsaved.count == 1 ? "The edits are lost if you do not save them." : "\(names). The edits are lost if you do not save them."
            alert.addButton(withTitle: unsaved.count == 1 ? "Save" : "Save All")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard Edits")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                unsaved.forEach { model.save($0) }
                // A script still waiting on a changed-on-disk decision cannot be saved: stay open.
                if !model.unsavedDocuments.isEmpty { return .terminateCancel }
            case .alertSecondButtonReturn:
                return .terminateCancel
            default:
                break
            }
        }
        let running = model.engine.runner.running.count
        guard running > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = running == 1 ? "A job is still running." : "\(running) jobs are still running."
        alert.informativeText = model.terminalIsConnected
            ? "Quitting stops them. The terminal version of Scheduler that is open carries on with the schedule."
            : "Quitting stops them. Scheduled jobs do not run while Scheduler is not open."
        alert.addButton(withTitle: "Quit and Stop")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }
}
