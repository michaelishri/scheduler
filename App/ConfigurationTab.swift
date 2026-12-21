import SchedulerCore
import SwiftUI

/// A text field that writes its value when editing ends, not on every key.
struct CommitTextField: View {
    let title: String
    let value: String
    var prompt = ""
    var monospaced = false
    /// Return false to refuse the new value; the field goes back to the old one.
    let commit: (String) -> Bool

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .font(monospaced ? Theme.mono() : .system(size: 13))
            .focused($focused)
            .modifier(FieldBox(focused: focused))
            .accessibilityLabel(title)
            .onAppear { text = value }
            .onChange(of: value) { _, new in
                if !focused { text = new }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { finish() }
            }
            .onSubmit { finish() }
            .onDisappear { finish() }
    }

    private func finish() {
        guard text != value else { return }
        if !commit(text) { text = value }
    }
}

struct ConfigurationTab: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    @State private var editing: StartTrigger?
    @State private var original: StartTrigger?
    @State private var minutes = ""
    @State private var pickingDays = false
    private enum Repeat: Hashable { case daily, weekdays, weekends, custom }

    /// Why the last arguments typed were refused, until they are typed again.
    @State private var argumentsNote: String?

    private var job: Job { entry.job }
    /// With no valid settings at all there is nothing sensible to edit. With a broken file but valid
    /// earlier settings, the form shows those, and a change here writes a good file again.
    private var broken: Bool { entry.error != nil && !entry.hasValidSettings }

    var body: some View {
        ScrollView {
            form
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
        }
        .onChange(of: entry.id) { argumentsNote = nil; editing = nil }
        .onChange(of: job.startTriggers) { editing = nil }
    }

    private func save(_ change: (inout Job) -> Void) {
        var next = job
        change(&next)
        if next != job { model.update(next) }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(Theme.label)
            .foregroundStyle(Theme.secondary)
            .line(12)
    }

    private func caption(_ text: String, color: Color = Theme.secondary) -> some View {
        Text(text)
            .font(Theme.caption)
            .foregroundStyle(color)
            .paragraph(12)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 18) {
            Group {
                VStack(alignment: .leading, spacing: 6) {
                    label("Name")
                    CommitTextField(title: "Name", value: job.name, prompt: "Job name") { text in
                        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return false }
                        save { $0.name = name }
                        return true
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    DescriptionEditor(value: job.description) { text in
                        guard var latest = model.engine.jobs.entry(entry.id)?.job else { return }
                        latest.description = text
                        model.update(latest)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    label("Script")
                    HStack(spacing: 8) {
                        CommitTextField(title: "Script", value: job.run, prompt: "~/scripts/example.sh", monospaced: true) { text in
                            save { $0.run = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            return true
                        }
                        Button("Choose…") { chooseScript() }
                            .buttonStyle(OutlineButtonStyle())
                    }
                    if let note = scriptNote {
                        caption(note, color: Theme.run)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    label("Arguments")
                    CommitTextField(
                        title: "Arguments", value: ShellWords.join(job.arguments), prompt: "--verbose \"two words\"", monospaced: true
                    ) { text in
                        guard let words = ShellWords.split(text) else {
                            argumentsNote = "A quote is not closed, so the arguments were not changed."
                            return false
                        }
                        argumentsNote = nil
                        save { $0.arguments = words }
                        return true
                    }
                    caption(
                        argumentsNote ?? "Passed to the script after its path. Separate them with spaces; quote one that has spaces in it.",
                        color: argumentsNote == nil ? Theme.secondary : Theme.run
                    )
                }

                triggers

                if !job.isManual {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            label("Enabled")
                            Switch(label: "Enabled", isOn: Binding(get: { job.enabled }, set: { value in save { $0.enabled = value } }))
                        }
                        caption("A paused job keeps its runs and can still be run by hand.")
                    }
                }
            }
            .disabled(broken)
            .opacity(broken ? 0.55 : 1)

            caption("Changes are saved to \(entry.fileName) as you make them.")

            VStack(spacing: 16) {
                Rectangle().fill(Theme.cardBorder).frame(height: 1)
                HStack(spacing: 0) {
                    caption(entry.groupID == nil ? "Deleting moves the job’s file to the Trash." : "Deleting takes the job out of its group’s file.")
                    Spacer(minLength: 16)
                    Button("Delete job…") { model.deleteCandidate = entry }
                        .buttonStyle(OutlineButtonStyle(tint: Theme.fail, weight: .semibold))
                }
            }
        }
    }

    private var scriptNote: String? {
        if job.run.isEmpty { return "Choose a script. The job will not run until it has one." }
        guard let url = job.scriptURL else { return "This is not a path to a file." }
        var isFolder: ObjCBool = false
        if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) { return "No file was found at this path." }
        return isFolder.boolValue ? "This path is a folder, not a script." : nil
    }

    private func chooseScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the script this job runs."
        panel.prompt = "Choose"
        if let current = job.scriptURL {
            panel.directoryURL = current.deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save { $0.run = Job.abbreviate(url) }
    }

    // MARK: Start triggers

    private var store: JobStore { model.engine.jobs }

    private func edit(_ trigger: StartTrigger, adding: Bool = false) {
        original = adding ? nil : trigger
        pickingDays = false
        if case .every(let value) = trigger { minutes = String(value) }
        editing = trigger
    }

    private func title(_ trigger: StartTrigger) -> String {
        switch trigger {
        case .every: "Duration"
        case .at: "Schedule"
        case .afterSuccess: "After success"
        }
    }

    private var triggers: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                label("Start triggers")
                Spacer()
                Menu("＋ Add trigger") {
                    Button("Duration") { edit(.every(minutes: 15), adding: true) }
                    Button("Schedule") { edit(.at(TimeOfDay(hour: 9, minute: 0)!, days: []), adding: true) }
                    Button("After success") { edit(.afterSuccess(jobID: ""), adding: true) }
                }
                .fixedSize()
                .disabled(editing != nil)
            }
            if job.isManual && editing == nil {
                Text("Manual")
                caption("This job runs only when you start it.")
            }
            ForEach(job.startTriggers, id: \.self) { trigger in
                HStack {
                    Button { edit(trigger) } label: {
                        HStack {
                            Image(systemName: trigger.source == nil ? "clock" : "arrow.turn.down.right")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(title(trigger)).font(Theme.label)
                                Text(store.label(trigger)).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu {
                        Button("Edit…") { edit(trigger) }
                        Button("Remove", role: .destructive) {
                            save { job in
                                job.startTriggers.removeAll { $0 == trigger }
                                if job.isManual { job.enabled = true }
                            }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Trigger actions")
                }
                .padding(10)
                .background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
                .disabled(editing != nil)
                if let id = trigger.source, let issue = store.problem(source: id, target: job.id) {
                    caption(issue + ". Edit or remove this trigger.", color: Theme.fail)
                }
            }
            if let editing { editor(editing) }
            if !job.isManual { caption("This job starts when any of these triggers fires.") }
        }
    }

    private func candidate(_ trigger: StartTrigger) -> StartTrigger? {
        switch trigger {
        case .every:
            guard let value = Int(minutes), value > 0, value <= 1440 || value == originalMinutes else { return nil }
            return .every(minutes: value)
        case .afterSuccess(let id):
            return store.problem(source: id, target: job.id) == nil ? trigger : nil
        case .at: return trigger.normalized
        }
    }

    private var originalMinutes: Int? {
        if case .every(let value) = original { return value }
        return nil
    }

    private func editor(_ trigger: StartTrigger) -> some View {
        let value = candidate(trigger)
        let duplicate = job.startTriggers.contains { $0 != original && $0.normalized == value }
        return VStack(alignment: .leading, spacing: 10) {
            label(title(trigger))
            switch trigger {
            case .every:
                HStack {
                    Text("Every")
                    TextField("Minutes", text: $minutes).frame(width: 70)
                    Text("minutes")
                }
                if value == nil { caption("Enter 1 to 1440 minutes.", color: Theme.fail) }
            case .afterSuccess(let source):
                let options = store.entries.filter { store.problem(source: $0.id, target: job.id) == nil }
                Menu {
                    ForEach(options) { item in
                        let group = item.groupID.flatMap { store.group($0)?.name }
                        Button([group, item.job.name].compactMap { $0 }.joined(separator: " / ") + " (\(item.id))") {
                            editing = .afterSuccess(jobID: item.id)
                        }
                    }
                } label: {
                    Text(source.isEmpty ? "Choose a job…" : "\(store.entry(source)?.job.name ?? source) (\(source))")
                }
                .disabled(options.isEmpty)
                caption(options.isEmpty ? "No eligible jobs available." : "Starts after the selected job succeeds.")
            case .at(let time, let days):
                HStack(spacing: 8) {
                    Text("At")
                        .fixedSize()
                    TimeBox(time: time) { time in
                        if case .at(_, let current) = editing { editing = .at(time, days: current) }
                    }
                    Text("Repeat")
                        .fixedSize()
                        .padding(.leading, 8)
                    SelectMenu(
                        label: "Repeat",
                        options: [
                            .init(value: Repeat.daily, label: "Every day"),
                            .init(value: Repeat.weekdays, label: "Weekdays"),
                            .init(value: Repeat.weekends, label: "Weekends"),
                            .init(value: Repeat.custom, label: "Chosen days…", separated: true),
                        ],
                        selection: repeatBinding(time: time, days: days)
                    )
                }
                if repeatKind(days) == .custom {
                    HStack(spacing: 4) {
                        ForEach(Weekday.allCases, id: \.self) { day in
                            DayChip(day: day, isOn: dayBinding(day))
                        }
                    }
                    caption(days.isEmpty ? "No days picked yet, so it runs every day." : "Runs only on the days picked.")
                }
            }
            if duplicate { caption("This trigger already exists.", color: Theme.fail) }
            HStack {
                Spacer()
                Button("Cancel") { editing = nil }
                Button(original == nil ? "Add" : "Save") {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    guard let current = editing, let chosen = candidate(current) else { return }
                    save { job in
                        if let original, let index = job.startTriggers.firstIndex(of: original) {
                            job.startTriggers[index] = chosen
                        } else {
                            if job.isManual { job.enabled = true }
                            job.startTriggers.append(chosen)
                        }
                    }
                    editing = nil
                }.disabled(value == nil || duplicate)
            }
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.cardBorder))
    }

    private func repeatKind(_ days: Set<Weekday>) -> Repeat {
        if pickingDays { return .custom }
        if days.isEmpty || days.count == 7 { return .daily }
        if days == Weekday.weekdays { return .weekdays }
        if days == Weekday.weekend { return .weekends }
        return .custom
    }

    private func repeatBinding(time: TimeOfDay, days: Set<Weekday>) -> Binding<Repeat> {
        Binding(
            get: { repeatKind(days) },
            set: { wanted in
                pickingDays = wanted == .custom
                switch wanted {
                case .daily: editing = .at(time, days: [])
                case .weekdays: editing = .at(time, days: Weekday.weekdays)
                case .weekends: editing = .at(time, days: Weekday.weekend)
                case .custom: break
                }
            }
        )
    }

    private func dayBinding(_ day: Weekday) -> Binding<Bool> {
        Binding(
            get: { if case .at(_, let days) = editing { days.contains(day) } else { false } },
            set: { on in
                guard case .at(let time, var days) = editing else { return }
                if on { days.insert(day) } else { days.remove(day) }
                // All seven is the same as none: every day.
                pickingDays = true
                editing = .at(time, days: days.count == 7 ? [] : days)
            }
        )
    }
}

/// One weekday that can be switched on or off.
struct DayChip: View {
    let day: Weekday
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(day.rawValue.capitalized)
                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Color.white : Theme.text)
                .frame(width: 38, height: 26)
                .background(isOn ? Theme.accent : Theme.control, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn ? Color.clear : Theme.buttonBorder))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.rawValue.capitalized)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

struct DescriptionEditor: View {
    let value: String
    let commit: (String) -> Void
    @State private var draft = ""
    @State private var original = ""
    @FocusState private var focused: Bool

    var body: some View {
        Text("Description").font(Theme.label).foregroundStyle(Theme.secondary)
        TextEditor(text: $draft)
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .frame(height: 68)
            .focused($focused)
            .padding(5)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Theme.accent : Theme.cardBorder))
            .accessibilityLabel("Description")
            .onChange(of: value, initial: true) { _, new in
                if !focused { draft = new; original = new }
            }
            .onChange(of: focused) { _, active in if !active { finish() } }
            .onDisappear { finish() }
    }

    private func finish() {
        if draft != original {
            original = draft
            commit(draft)
        } else {
            draft = value
            original = value
        }
    }
}

struct DescriptionInfo: View {
    let text: String
    @State private var showing = false

    var body: some View {
        if !text.isEmpty {
            Button { showing.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.plain)
                .help("Show description")
                .accessibilityLabel("Show description")
                .popover(isPresented: $showing) {
                    ScrollView {
                        Text(verbatim: text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                    .frame(width: 340, height: 180)
                }
        }
    }
}
