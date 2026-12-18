import Foundation
import SchedulerControl
import SchedulerCore

/// A question asked over the screens: some words, perhaps a line to type, and the answers.
struct Dialog {
    struct Choice {
        var title: String
        var kind: TUIApp.ButtonKind = .primary
        var action: () -> Void
    }

    /// Tells one question from the next, so the answer that starts highlighted is set once.
    var id: String
    var title: String
    var message = ""
    /// The text a line to type starts with. Nil for a question with no line to type.
    var field: String?
    var choices: [Choice]
    /// One answer to a line, as a menu, not side by side.
    var vertical = false
    /// The answer highlighted at first: the one that changes least.
    var initial = 0
    /// The answer Return gives while a line is being typed.
    var confirm: Int?
    var cancel: () -> Void
}

extension TUIApp {
    /// A question of the screens' own, not one the model asks.
    enum LocalDialog: Equatable {
        case quitWhileRunning(Int)
        case quitUnsaved
        case newMenu
        case move(String)
        case newToken
        /// Throw away the edits to the script at this path?
        case revert(String)
    }

    private func currentDialog() -> Dialog? {
        if let message = model.alertMessage {
            return Dialog(
                id: "alert:\(message)", title: "Scheduler", message: message,
                choices: [Dialog.Choice(title: "OK") { [weak self] in self?.model.alertMessage = nil }],
                cancel: { [weak self] in self?.model.alertMessage = nil }
            )
        }
        if let prompt = model.namePrompt {
            let cancel = { [weak self] in
                guard let self else { return }
                model.namePrompt = nil
            }
            return Dialog(
                id: "name:\(prompt.purpose)", title: prompt.title, field: prompt.text,
                choices: [
                    Dialog.Choice(title: "Cancel", kind: .plain, action: cancel),
                    Dialog.Choice(title: prompt.confirm) { [weak self] in
                        guard let self else { return }
                        model.namePrompt?.text = dialogField.text
                        model.commitNamePrompt()
                    },
                ],
                initial: 1, confirm: 1, cancel: cancel
            )
        }
        if let entry = model.deleteCandidate {
            let unsaved = model.document(for: entry)?.isDirty == true ? " Unsaved edits to the script will be lost." : ""
            let message = entry.groupID != nil
                ? "This takes the job out of \(entry.fileName) and removes its run history. The script itself is not touched." + unsaved
                : "This moves \(entry.fileName) to the Trash and removes the job’s run history. The script itself is not touched." + unsaved
            let cancel = { [weak self] in
                guard let self else { return }
                model.deleteCandidate = nil
            }
            return Dialog(
                id: "delete:\(entry.id)", title: "Delete “\(entry.job.name)”?", message: message,
                choices: [
                    Dialog.Choice(title: "Cancel", kind: .plain, action: cancel),
                    Dialog.Choice(title: "Delete job", kind: .danger) { [weak self] in
                        guard let self else { return }
                        model.deleteCandidate = nil
                        model.delete(entry)
                    },
                ],
                cancel: cancel
            )
        }
        if let group = model.deleteGroupCandidate {
            let count = group.jobIDs.count
            let jobs = count == 0 ? "" : count == 1 ? " and removes the run history of its job" : " and removes the run history of its \(count) jobs"
            let cancel = { [weak self] in
                guard let self else { return }
                model.deleteGroupCandidate = nil
            }
            return Dialog(
                id: "delete-group:\(group.id)", title: "Delete “\(group.name)”?",
                message: "This moves \(group.fileName) to the Trash\(jobs). The scripts themselves are not touched.",
                choices: [
                    Dialog.Choice(title: "Cancel", kind: .plain, action: cancel),
                    Dialog.Choice(title: "Delete group", kind: .danger) { [weak self] in
                        guard let self else { return }
                        model.deleteGroupCandidate = nil
                        model.deleteGroup(group)
                    },
                ],
                cancel: cancel
            )
        }
        return localDialog.flatMap { local($0) }
    }

    private func local(_ kind: LocalDialog) -> Dialog? {
        let cancel = { [weak self] in
            guard let self else { return }
            localDialog = nil
        }
        let cancelChoice = Dialog.Choice(title: "Cancel", kind: .plain, action: cancel)
        switch kind {
        case .quitWhileRunning(let running):
            let others = model.keeper.local?.participants.isEmpty == false
            return Dialog(
                id: "quit-running", title: running == 1 ? "A job is still running." : "\(running) jobs are still running.",
                message: others
                    ? "Quitting stops them. Another copy of Scheduler that is open carries on with the schedule."
                    : "Quitting stops them. Scheduled jobs do not run while Scheduler is not open.",
                choices: [cancelChoice, Dialog.Choice(title: "Quit and Stop", kind: .danger) { [weak self] in
                    guard let self else { return }
                    localDialog = nil
                    onQuit?()
                }],
                cancel: cancel
            )
        case .quitUnsaved:
            let unsaved = model.unsavedDocuments
            guard !unsaved.isEmpty else { return nil }
            let names = unsaved.map(\.url.lastPathComponent).sorted().joined(separator: ", ")
            return Dialog(
                id: "quit-unsaved",
                title: unsaved.count == 1 ? "Save the edits to \(names)?" : "Save the edits to \(unsaved.count) scripts?",
                message: unsaved.count == 1 ? "The edits are lost if you do not save them." : "\(names). The edits are lost if you do not save them.",
                choices: [
                    Dialog.Choice(title: "Discard Edits", kind: .danger) { [weak self] in
                        guard let self else { return }
                        localDialog = nil
                        unsaved.forEach { $0.revert() }
                        askToQuit()
                    },
                    cancelChoice,
                    Dialog.Choice(title: unsaved.count == 1 ? "Save" : "Save All") { [weak self] in
                        guard let self else { return }
                        localDialog = nil
                        unsaved.forEach { model.save($0) }
                        // A script that could not be saved keeps the program open, with the reason on screen.
                        if model.unsavedDocuments.isEmpty { askToQuit() }
                    },
                ],
                initial: 2, cancel: cancel
            )
        case .newMenu:
            var choices = [Dialog.Choice(title: "New job") { [weak self] in
                self?.localDialog = nil
                self?.model.newJob()
            }]
            if let group = model.contextGroup, group.hasValidSettings {
                choices.append(Dialog.Choice(title: "New job in “\(group.name)”") { [weak self] in
                    self?.localDialog = nil
                    self?.model.newJob(in: group.id)
                })
            }
            choices.append(Dialog.Choice(title: "New group…") { [weak self] in
                self?.localDialog = nil
                self?.model.askForNewGroup()
            })
            return Dialog(id: "new", title: "New", choices: choices, vertical: true, initial: choices.count == 3 ? 1 : 0, cancel: cancel)
        case .move(let jobID):
            guard let session = model.session, let entry = session.entry(jobID) else { return nil }
            var choices = session.groups.filter { $0.id != entry.groupID && $0.hasValidSettings }.map { group in
                Dialog.Choice(title: group.name) { [weak self] in
                    self?.localDialog = nil
                    self?.model.move(jobID, toGroup: group.id)
                }
            }
            if entry.groupID != nil {
                choices.append(Dialog.Choice(title: "No group") { [weak self] in
                    self?.localDialog = nil
                    self?.model.removeFromGroup(jobID)
                })
            }
            choices.append(Dialog.Choice(title: "New group…") { [weak self] in
                self?.localDialog = nil
                self?.model.askForNewGroup(moving: jobID)
            })
            return Dialog(id: "move:\(jobID)", title: "Move “\(entry.job.name)” to", choices: choices, vertical: true, cancel: cancel)
        case .revert(let path):
            guard let document = model.unsavedDocuments.first(where: { $0.url.path == path }) else { return nil }
            return Dialog(
                id: "revert:\(path)", title: "Revert \(document.url.lastPathComponent)?",
                message: "This throws away the edits and goes back to the saved script.",
                choices: [cancelChoice, Dialog.Choice(title: "Revert", kind: .danger) { [weak self] in
                    self?.localDialog = nil
                    document.revert()
                }],
                cancel: cancel
            )
        case .newToken:
            return Dialog(
                id: "token", title: "Make a new token?",
                message: "Clients set up with the old token stop working until they are given the new one.",
                choices: [cancelChoice, Dialog.Choice(title: "Make New Token") { [weak self] in
                    self?.localDialog = nil
                    self?.makeNewToken()
                }],
                cancel: cancel
            )
        }
    }

    /// The question on screen, with the highlighted answer set when it is a new one.
    private func activeDialog() -> Dialog? {
        guard let dialog = currentDialog() else {
            dialogID = nil
            // A question that can no longer be asked (its job is gone) is dropped.
            if localDialog != nil { localDialog = nil }
            return nil
        }
        if dialog.id != dialogID {
            dialogID = dialog.id
            dialogChoice = min(dialog.initial, dialog.choices.count - 1)
            dialogField = LineField(dialog.field ?? "")
        }
        return dialog
    }

    func drawDialog() {
        guard let dialog = activeDialog() else { return }
        coverEverything()
        let width = min(max(Cells.width(of: dialog.title) + 4, dialog.vertical ? 36 : 54), frame.width - 6)
        let inner = width - 4
        let message = dialog.message.isEmpty ? [] : wrap(dialog.message, width: inner)
        let buttons = dialog.vertical ? dialog.choices.count : 1
        var height = 2 + 1 + (message.isEmpty ? 0 : message.count + 1) + (dialog.field == nil ? 0 : 2) + 1 + buttons
        height = min(height, frame.height - 2)
        let box = Rect(x: (frame.width - width) / 2, y: max((frame.height - height) / 2 - 1, 0), width: width, height: height)
        let border = Style(palette.line)
        frame.fill(box, " ", style: palette.plain)
        frame.put("╭" + String(repeating: "─", count: width - 2) + "╮", x: box.x, y: box.y, style: border)
        frame.put("╰" + String(repeating: "─", count: width - 2) + "╯", x: box.x, y: box.maxY - 1, style: border)
        for y in (box.y + 1)..<(box.maxY - 1) {
            frame.put("│", x: box.x, y: y, style: border)
            frame.put("│", x: box.maxX - 1, y: y, style: border)
        }
        let area = box.inset(left: 2, top: 1, right: 2, bottom: 1)
        var y = area.y
        fitted(dialog.title, area.x, y, width: area.width, palette.title, in: area)
        y += 2
        for line in message {
            put(line, area.x, y, palette.plain, in: area)
            y += 1
        }
        if !message.isEmpty { y += 1 }
        if dialog.field != nil {
            let field = Rect(x: area.x, y: y, width: area.width, height: 1)
            drawField(dialogField, field, focused: true)
            on(field, "dialog:field") { [weak self] mouse in self?.dialogField.click(cell: mouse.at.x - field.x - 1, width: field.width - 2) }
            y += 2
        }
        if dialog.vertical {
            for (index, choice) in dialog.choices.enumerated() {
                let row = Rect(x: area.x, y: y + index, width: area.width, height: 1).intersection(area)
                fitted(choice.title, row.x + 1, row.y, width: row.width - 2, palette.plain, in: row)
                if index == dialogChoice { select(row, focused: true) }
                on(row, "dialog:\(index)") { _ in choice.action() }
            }
        } else {
            // Side by side at the far end, the highlighted one filled.
            var x = area.maxX - dialog.choices.reduce(0) { $0 + buttonWidth($1.title) + 1 } + 1
            let row = area.maxY - 1
            for (index, choice) in dialog.choices.enumerated() {
                let chosen = index == dialogChoice
                x = button(choice.title, id: "dialog:\(index)", x: x, y: row, kind: chosen ? choice.kind == .plain ? .primary : choice.kind : .plain, in: area) {
                    choice.action()
                } + 1
            }
        }
    }

    /// A line being typed, or one that can be: its text on a strip, with the cursor when it has the keys.
    func drawField(_ field: LineField, _ rect: Rect, focused: Bool, placeholder: String = "") {
        let style = colorless ? Style(underline: true) : Style(palette.text, on: palette.band)
        frame.fill(rect, " ", style: style)
        let shown = field.window(width: rect.width - 2)
        if field.text.isEmpty, !focused {
            put(Cells.fit(placeholder, rect.width - 2), rect.x + 1, rect.y, style.with { $0.foreground = palette.faint }, in: rect)
        } else {
            put(shown.text, rect.x + 1, rect.y, style, in: rect)
        }
        if focused { frame.cursor = Point(rect.x + 1 + shown.cursorCell, rect.y) }
    }

    /// The keys of a question. False when no question is on screen.
    func dialogKey(_ press: KeyPress) -> Bool {
        guard let dialog = activeDialog() else { return false }
        let count = dialog.choices.count
        if press.key == .escape || press == .control("c") || press == .control("g") {
            dialog.cancel()
            return true
        }
        if dialog.field != nil {
            if press.key == .enter {
                dialog.choices[dialog.confirm ?? dialogChoice].action()
            } else if press.key == .tab {
                dialogChoice = (dialogChoice + 1) % count
            } else {
                dialogField.key(press)
            }
            return true
        }
        switch (press.key, press.modifiers) {
        case (.enter, _), (.character(" "), []):
            dialog.choices[dialogChoice].action()
        case (.left, _), (.up, _), (.tab, .shift), (.character("h"), []), (.character("k"), []):
            dialogChoice = (dialogChoice + count - 1) % count
        case (.right, _), (.down, _), (.tab, _), (.character("l"), []), (.character("j"), []):
            dialogChoice = (dialogChoice + 1) % count
        default:
            break
        }
        return true
    }

    func dialogPaste(_ text: String) -> Bool {
        guard let dialog = activeDialog() else { return false }
        if dialog.field != nil { dialogField.insert(text) }
        return true
    }

    func dialogHints() -> [Hint]? {
        guard let dialog = currentDialog() else { return nil }
        if dialog.field != nil { return [Hint("⏎", dialog.choices[dialog.confirm ?? 0].title.lowercased()), Hint("Esc", "cancel")] }
        return [Hint(dialog.vertical ? "↑↓" : "←→", "choose"), Hint("⏎", "confirm"), Hint("Esc", "cancel")]
    }

    /// Asks before quitting when that would lose edits or stop a job. False when there is nothing to ask.
    func requestQuit() -> Bool {
        if !model.unsavedDocuments.isEmpty {
            localDialog = .quitUnsaved
            return true
        }
        // Only the copy that runs the jobs stops them by quitting.
        if model.keeper.local != nil, model.runningCount > 0 {
            localDialog = .quitWhileRunning(model.runningCount)
            return true
        }
        return false
    }

    // MARK: The keys that act on a job or a group

    func jobKey(_ press: KeyPress) {
        guard let session = model.session else { return }
        let entry = targetEntry
        let group = model.selectedGroup ?? model.contextGroup
        switch (press.key, press.modifiers) {
        case (.character("r"), []):
            if let entry, !session.isRunning(entry.id) { model.runNow(entry.id) }
        case (.character("s"), []):
            if let entry, session.isRunning(entry.id) {
                model.stop(entry.id)
            } else if let group, session.isRunningGroup(group.id) {
                model.stopGroup(group.id)
            }
        case (.character("R"), _):
            if let group, !session.isRunningGroup(group.id) { model.runGroup(group.id) }
        case (.character("T"), _):
            if let group, !session.isRunningGroup(group.id) { model.runGroup(group.id, mode: .together) }
        case (.character(" "), []):
            if let entry { model.setEnabled(entry.id, !(model.job(entry.id) ?? entry.job).enabled) }
        case (.character("n"), []):
            // With a group in view there is a choice to make; without one, a new job is all it can mean.
            if model.contextGroup?.hasValidSettings == true { localDialog = .newMenu } else { model.newJob() }
        case (.character("N"), _):
            model.askForNewGroup()
        case (.character("c"), []), (.function(2), _):
            if let entry {
                model.askToRename(job: entry)
            } else if let group = model.selectedGroup {
                model.askToRename(group: group)
            }
        case (.character("m"), []):
            if let entry { localDialog = .move(entry.id) }
        case (.character("d"), []), (.delete, _):
            if let entry {
                model.deleteCandidate = entry
            } else if let group = model.selectedGroup {
                model.deleteGroupCandidate = group
            }
        case (.character("e"), []):
            if let url = entry?.job.scriptURL {
                openInEditor(url)
            } else if entry == nil, let group = model.selectedGroup {
                openInEditor(model.fileURL(of: group))
            }
        case (.character("E"), _):
            if let entry {
                openInEditor(model.fileURL(of: entry))
            } else if let group = model.selectedGroup {
                openInEditor(model.fileURL(of: group))
            }
        case (.character("o"), []):
            if let url = entry?.job.scriptURL {
                reveal(url)
            } else if entry == nil, let group = model.selectedGroup {
                reveal(model.fileURL(of: group))
            }
        case (.character("K"), _), (.up, .shift):
            reorder(entry, by: -1)
        case (.character("J"), _), (.down, .shift):
            reorder(entry, by: 1)
        case (.character("["), _):
            if let entry = model.selectedEntry { stepRun(entry.id, older: true) }
        case (.character("]"), _):
            if let entry = model.selectedEntry { stepRun(entry.id, older: false) }
        case (.character("f"), []):
            if model.selectedEntry != nil, model.tab == .runs || model.tab == .output { toggleFollow() }
        case (.character("y"), []):
            copyOutput()
        case (.character(","), []):
            openSettings()
        case (.character("r"), .control):
            model.refreshFromDisk()
            flash("Job files read again")
        case (.character("l"), .control):
            onRedrawAll?()
        default:
            break
        }
    }

    /// Moves a job one place up or down in its group's order.
    private func reorder(_ entry: JobEntry?, by step: Int) {
        guard let entry, let groupID = entry.groupID, let group = model.session?.group(groupID),
              let index = group.jobIDs.firstIndex(of: entry.id), group.jobIDs.indices.contains(index + step) else { return }
        model.reorder(groupID, from: index, to: index + step)
        // On the group's page the highlight goes with the job.
        if model.selectedGroup != nil { groupRow = index + step }
    }

    func jobHints() -> [Hint] {
        guard let session = model.session else { return [] }
        var hints: [Hint] = []
        if let entry = targetEntry {
            hints.append(session.isRunning(entry.id) ? Hint("s", "stop") : Hint("r", "run now"))
            hints.append(Hint("Space", entry.job.enabled ? "pause" : "resume"))
        } else if let group = model.selectedGroup {
            hints.append(session.isRunningGroup(group.id) ? Hint("s", "stop") : Hint("R", "run all"))
        }
        hints.append(Hint("n", "new"))
        if targetEntry != nil || model.selectedGroup != nil { hints.append(Hint("d", "delete")) }
        return hints
    }
}
