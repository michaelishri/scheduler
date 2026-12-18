import Foundation
import SchedulerControl
import SchedulerCore

extension TUIApp {
    /// Something on the Configuration tab that the keys can be on.
    enum FormItem: Equatable {
        case name, script, kind, minutes, time, repeats, days, enabled, delete
    }

    enum ScheduleKind: String, CaseIterable {
        case at = "At a time"
        case every = "Every…"
        case manual = "Manual only"

        init(_ schedule: Schedule) {
            switch schedule {
            case .at: self = .at
            case .every: self = .every
            case .manual: self = .manual
            }
        }
    }

    enum Repeat: String, CaseIterable {
        case daily = "Every day"
        case weekdays = "Weekdays"
        case weekends = "Weekends"
        case custom = "Chosen days…"
    }

    /// One line of the form.
    private enum FormRow {
        case item(FormItem)
        case note(String, warning: Bool)
        case gap
    }

    private func repeatKind(_ days: Set<Weekday>) -> Repeat {
        if pickingDays { return .custom }
        if days.isEmpty || days.count == 7 { return .daily }
        if days == Weekday.weekdays { return .weekdays }
        if days == Weekday.weekend { return .weekends }
        return .custom
    }

    private func scriptNote(_ job: Job) -> String? {
        if job.run.isEmpty { return "Choose a script. The job will not run until it has one." }
        guard let url = job.scriptURL else { return "This is not a path to a file." }
        var isFolder: ObjCBool = false
        if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) { return "No file was found at this path." }
        return isFolder.boolValue ? "This path is a folder, not a script." : nil
    }

    /// With no valid settings at all there is nothing sensible to change.
    private func isBroken(_ entry: JobEntry) -> Bool { entry.error != nil && !entry.hasValidSettings }

    private func rows(_ entry: JobEntry, width: Int) -> [FormRow] {
        let job = entry.job
        let noteWidth = max(width - Self.formLabel - 1, 10)
        func notes(_ text: String, warning: Bool = false) -> [FormRow] { wrap(text, width: noteWidth).map { .note($0, warning: warning) } }
        var rows: [FormRow] = [.item(.name), .item(.script)]
        if let note = scriptNote(job) { rows += notes(note, warning: true) }
        rows += [.gap, .item(.kind)]
        switch job.schedule {
        case .manual:
            rows += notes("No schedule. This job runs only when you start it.")
        case .every:
            rows.append(.item(.minutes))
        case .at(_, let days):
            rows += [.item(.time), .item(.repeats)]
            if repeatKind(days) == .custom {
                rows.append(.item(.days))
                rows += notes(days.isEmpty ? "No days picked yet, so it runs every day." : "Runs only on the days picked.")
            }
        }
        // With no schedule there is nothing to pause.
        if !job.isManual {
            rows += [.gap, .item(.enabled)]
            rows += notes("A paused job keeps its runs and can still be run by hand.")
        }
        rows.append(.gap)
        rows += wrap("Changes are saved to \(entry.fileName) as you make them.", width: width).map { .note($0, warning: false) }
        rows.append(.item(.delete))
        return rows
    }

    private static let formLabel = 11

    private func items(_ rows: [FormRow]) -> [FormItem] {
        rows.compactMap { if case .item(let item) = $0 { item } else { nil } }
    }

    func drawConfiguration(_ entry: JobEntry, _ area: Rect) {
        let job = entry.job
        let broken = isBroken(entry)
        let rows = rows(entry, width: area.width)
        let items = items(rows)
        if !items.contains(formItem) { formItem = items.first ?? .name }
        let focused = focus == .detail && !broken
        // Keep the line the keys are on in view when the form is taller than the pane.
        if let at = rows.firstIndex(where: { if case .item(let item) = $0 { item == formItem } else { false } }) {
            if at < formTop { formTop = at }
            if at >= formTop + area.height { formTop = at - area.height + 1 }
        }
        formTop = min(max(formTop, 0), max(rows.count - area.height, 0))
        let valueX = area.x + Self.formLabel
        let dim = broken ? Style(palette.faint) : palette.dim

        for offset in 0..<area.height {
            let index = formTop + offset
            guard index < rows.count else { break }
            let y = area.y + offset
            let line = Rect(x: area.x, y: y, width: area.width, height: 1)
            switch rows[index] {
            case .gap:
                continue
            case .note(let text, let warning):
                // Notes about the whole form start at the edge; the others sit under their field.
                let whole = text.hasPrefix("Changes are saved") || index > 0 && { if case .note(let before, _) = rows[index - 1] { before.hasPrefix("Changes are saved") } else { false } }()
                put(text, whole ? area.x : valueX + 1, y, warning ? Style(palette.run) : dim, in: line)
            case .item(let item):
                let here = focused && formItem == item
                let label: String = switch item {
                case .name: "Name"
                case .script: "Script"
                case .kind: "Schedule"
                case .minutes: "Every"
                case .time: "At"
                case .repeats: "Repeat"
                case .days: ""
                case .enabled: "Enabled"
                case .delete: ""
                }
                put(label, area.x, y, here ? Style(palette.accentText, bold: true) : dim, in: line)
                on(line, "form:\(index)") { [weak self] _ in
                    guard let self, !broken || item == .delete else { return }
                    if formItem != item { _ = commitFormEdit(entry) }
                    focus = .detail
                    formItem = item
                }
                switch item {
                case .name, .script, .minutes, .time:
                    let width = item == .minutes ? 7 : item == .time ? 8 : area.maxX - valueX
                    let field = Rect(x: valueX, y: y, width: width, height: 1)
                    let value: String = switch item {
                    case .name: job.name
                    case .script: job.run
                    case .minutes: if case .every(let minutes) = job.schedule { String(minutes) } else { "" }
                    default: if case .at(let time, _) = job.schedule { time.string } else { "" }
                    }
                    if here, let formEdit {
                        drawField(formEdit, field, focused: true)
                    } else {
                        drawField(LineField(value), field, focused: false, placeholder: item == .name ? "Job name" : item == .script ? "~/scripts/example.sh" : "")
                        if here { select(field, focused: true) }
                    }
                    if item == .minutes { put("minutes", field.maxX + 1, y, palette.plain, in: line) }
                    on(field, "field:\(index)") { [weak self] mouse in
                        guard let self, !broken else { return }
                        if formItem != item { _ = commitFormEdit(entry) }
                        focus = .detail
                        formItem = item
                        // A click in a field starts typing there.
                        if formEdit == nil { formEdit = LineField(value) }
                        formEdit?.click(cell: mouse.at.x - field.x - 1, width: field.width - 2)
                    }
                case .kind:
                    var x = valueX
                    for kind in ScheduleKind.allCases {
                        let picked = ScheduleKind(job.schedule) == kind
                        var style = picked ? Style(palette.text, on: palette.band, bold: true) : dim
                        if picked, here, !colorless { style = Style(palette.onAccent, on: palette.accent, bold: true) }
                        if colorless, picked { style = Style(bold: true, underline: !here, inverse: here) }
                        let start = x
                        x = put(" \(kind.rawValue) ", x, y, style, in: line) + 1
                        on(Rect(x: start, y: y, width: x - start - 1, height: 1).intersection(line), "kind:\(kind.rawValue)") { [weak self] _ in
                            guard let self, !broken else { return }
                            focus = .detail
                            formItem = .kind
                            setKind(kind, entry)
                        }
                    }
                case .repeats:
                    guard case .at(_, let days) = job.schedule else { continue }
                    // One choice at a time, with arrows either side: there is no room for all four.
                    let text = repeatKind(days).rawValue
                    let end = put("‹ \(text) ›", valueX + 1, y, here ? Style(palette.text, bold: true) : palette.plain, in: line)
                    let rect = Rect(x: valueX + 1, y: y, width: end - valueX - 1, height: 1)
                    if here { select(rect, focused: true) }
                    on(rect, "repeat") { [weak self] mouse in
                        guard let self, !broken else { return }
                        focus = .detail
                        formItem = .repeats
                        stepRepeat(mouse.at.x <= rect.x + 1 ? -1 : 1, entry)
                    }
                case .days:
                    guard case .at(_, let days) = job.schedule else { continue }
                    var x = valueX
                    for (number, day) in Weekday.allCases.enumerated() {
                        let isOn = days.contains(day)
                        var style = isOn ? Style(palette.onAccent, on: palette.accent, bold: true) : Style(palette.secondary, on: palette.band)
                        if colorless { style = Style(bold: isOn, inverse: isOn) }
                        if here, formDay == number { style.underline = true }
                        let start = x
                        x = put(" \(day.rawValue.capitalized) ", x, y, style, in: line) + 1
                        on(Rect(x: start, y: y, width: x - start - 1, height: 1).intersection(line), "day:\(day.rawValue)") { [weak self] _ in
                            guard let self, !broken else { return }
                            focus = .detail
                            formItem = .days
                            formDay = number
                            toggleDay(day, entry)
                        }
                    }
                case .enabled:
                    let end = put(job.enabled ? "[x] On" : "[ ] Off", valueX + 1, y, palette.plain, in: line)
                    let rect = Rect(x: valueX + 1, y: y, width: end - valueX - 1, height: 1)
                    if here { select(rect, focused: true) }
                    on(rect, "enabled") { [weak self] _ in
                        guard let self, !broken else { return }
                        focus = .detail
                        formItem = .enabled
                        model.setEnabled(entry.id, !job.enabled)
                    }
                case .delete:
                    let title = "Delete job…"
                    let width = buttonWidth(title)
                    let note = entry.groupID == nil ? "Deleting moves the job’s file to the Trash." : "Deleting takes the job out of its group’s file."
                    fitted(note, area.x, y, width: area.width - width - 1, palette.dim, in: line)
                    button(title, id: "form:delete", x: area.maxX - width, y: y, kind: here ? .danger : .plain, in: line) { [weak self] in
                        self?.model.deleteCandidate = entry
                    }
                }
            }
        }
        if broken {
            put(Cells.fit("These settings cannot be changed until the file is fixed.", area.width), area.x, min(area.y + rows.count + 1, area.maxY - 1), Style(palette.run), in: area)
        }
        onWheel(area) { [weak self] direction in self?.formTop += direction }
    }

    /// Changes the job. Built on what has already been asked for, so quick changes do not undo each other.
    private func save(_ entry: JobEntry, _ change: (inout Job) -> Void) {
        let current = model.job(entry.id) ?? entry.job
        var next = current
        change(&next)
        if next != current { model.update(next) }
    }

    /// The job as the form should treat it: with the changes that are on their way.
    private func latest(_ entry: JobEntry) -> Job { model.job(entry.id) ?? entry.job }

    private func setKind(_ wanted: ScheduleKind, _ entry: JobEntry) {
        let schedule = latest(entry).schedule
        let current = ScheduleKind(schedule)
        guard wanted != current else { return }
        // The schedule last set for each kind is kept, so switching back and forth loses nothing.
        rememberedSchedules[current] = schedule
        let fallback: Schedule = switch wanted {
        case .at: .at(TimeOfDay(hour: 9, minute: 0)!, days: [])
        case .every: .every(minutes: 15)
        case .manual: .manual
        }
        pickingDays = false
        save(entry) {
            $0.schedule = rememberedSchedules[wanted] ?? fallback
            // A job with no schedule is never paused.
            if wanted == .manual { $0.enabled = true }
        }
    }

    private func stepRepeat(_ step: Int, _ entry: JobEntry) {
        guard case .at(let time, let days) = latest(entry).schedule else { return }
        let all = Repeat.allCases
        let index = all.firstIndex(of: repeatKind(days)) ?? 0
        let wanted = all[(index + step + all.count) % all.count]
        pickingDays = wanted == .custom
        switch wanted {
        case .daily: save(entry) { $0.schedule = .at(time, days: []) }
        case .weekdays: save(entry) { $0.schedule = .at(time, days: Weekday.weekdays) }
        case .weekends: save(entry) { $0.schedule = .at(time, days: Weekday.weekend) }
        case .custom: break
        }
    }

    private func toggleDay(_ day: Weekday, _ entry: JobEntry) {
        guard case .at(let time, var days) = latest(entry).schedule else { return }
        if days.contains(day) { days.remove(day) } else { days.insert(day) }
        pickingDays = true
        // All seven is the same as none: every day.
        save(entry) { $0.schedule = .at(time, days: days.count == 7 ? [] : days) }
    }

    /// Takes what was typed. False, with the reason on the bottom line, when it cannot be used.
    @discardableResult
    func commitFormEdit(_ entry: JobEntry) -> Bool {
        guard let edit = formEdit else { return true }
        let text = edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch formItem {
        case .name:
            guard !text.isEmpty else { return refuse("A job needs a name.") }
            save(entry) { $0.name = text }
        case .script:
            save(entry) { $0.run = text }
        case .minutes:
            guard let value = Int(text), value >= 1 else { return refuse("Minutes are a whole number, 1 or more.") }
            save(entry) { $0.schedule = .every(minutes: min(value, 1440)) }
        case .time:
            guard let time = TimeOfDay(string: text), case .at(_, let days) = latest(entry).schedule else { return refuse("A time looks like 09:30.") }
            save(entry) { $0.schedule = .at(time, days: days) }
        default:
            break
        }
        formEdit = nil
        return true
    }

    private func refuse(_ why: String) -> Bool {
        flash(why)
        return false
    }

    private func startFormEdit(_ entry: JobEntry) {
        let job = latest(entry)
        switch formItem {
        case .name: formEdit = LineField(job.name)
        case .script: formEdit = LineField(job.run)
        case .minutes: if case .every(let minutes) = job.schedule { formEdit = LineField(String(minutes)) }
        case .time: if case .at(let time, _) = job.schedule { formEdit = LineField(time.string) }
        default: break
        }
    }

    private func moveForm(_ step: Int, _ entry: JobEntry) {
        // The lines as they will be once the changes on their way are made.
        var entry = entry
        entry.job = latest(entry)
        let items = items(rows(entry, width: max(frame.width, 40)))
        guard let index = items.firstIndex(of: formItem) else { return }
        formItem = items[min(max(index + step, 0), items.count - 1)]
    }

    func configurationKey(_ press: KeyPress, _ entry: JobEntry) -> Bool {
        if isBroken(entry) {
            if press.key == .left {
                focus = .sidebar
                return true
            }
            return false
        }
        switch (press.key, press.modifiers) {
        case (.up, []), (.character("k"), []): moveForm(-1, entry)
        case (.down, []), (.character("j"), []): moveForm(1, entry)
        case (.home, _): moveForm(-99, entry)
        case (.end, _): moveForm(99, entry)
        case (.enter, _):
            switch formItem {
            case .name, .script, .minutes, .time: startFormEdit(entry)
            case .kind: setKind(ScheduleKind.allCases[(ScheduleKind.allCases.firstIndex(of: ScheduleKind(latest(entry).schedule))! + 1) % 3], entry)
            case .repeats: stepRepeat(1, entry)
            case .days: toggleDay(Weekday.allCases[formDay], entry)
            case .enabled: model.setEnabled(entry.id, !latest(entry).enabled)
            case .delete: model.deleteCandidate = entry
            }
        case (.left, []), (.right, []), (.character("h"), []), (.character("l"), []):
            let step = press.key == .left || press.key == .character("h") ? -1 : 1
            switch formItem {
            case .kind:
                let index = ScheduleKind.allCases.firstIndex(of: ScheduleKind(latest(entry).schedule))! + step
                if ScheduleKind.allCases.indices.contains(index) { setKind(ScheduleKind.allCases[index], entry) }
            case .repeats: stepRepeat(step, entry)
            case .days: formDay = min(max(formDay + step, 0), 6)
            default:
                guard step < 0 else { return false }
                focus = .sidebar
            }
        case (.character(" "), []):
            switch formItem {
            case .days: toggleDay(Weekday.allCases[formDay], entry)
            case .enabled: model.setEnabled(entry.id, !latest(entry).enabled)
            default: return false
            }
        default:
            return false
        }
        return true
    }

    /// The keys while a field of the form is being typed in. False when none is.
    func formEditKey(_ press: KeyPress) -> Bool {
        guard formEdit != nil, let entry = model.selectedEntry else {
            formEdit = nil
            return false
        }
        switch (press.key, press.modifiers) {
        case (.escape, _), (.character("c"), .control), (.character("g"), .control):
            formEdit = nil
        case (.enter, _):
            commitFormEdit(entry)
        case (.up, []):
            if commitFormEdit(entry) { moveForm(-1, entry) }
        case (.down, []):
            if commitFormEdit(entry) { moveForm(1, entry) }
        case (.tab, []) where formItem == .script:
            // As in a shell: Tab finishes the file's name as far as it can.
            if let text = formEdit?.text, let completed = PathCompletion.complete(text) {
                formEdit = LineField(completed)
            }
        case (.character("s"), .control):
            commitFormEdit(entry)
        default:
            formEdit?.key(press)
        }
        return true
    }
}
