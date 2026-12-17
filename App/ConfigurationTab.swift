import SchedulerCore
import SwiftUI

/// A text field that writes its value when editing ends, not on every key.
struct CommitTextField: View {
    let title: String
    let value: String
    var prompt = ""
    /// Return false to refuse the new value; the field goes back to the old one.
    let commit: (String) -> Bool

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .focused($focused)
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

    private enum Kind: Hashable { case every, at }

    /// The other kind of schedule, kept so switching back and forth loses nothing.
    @State private var otherSchedule: Schedule?

    private var job: Job { entry.job }
    private var broken: Bool { entry.error != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            form
                .frame(minWidth: 380, maxWidth: .infinity)
            Divider()
            JobFilePanel(entry: entry)
                .frame(width: 300)
        }
    }

    private func save(_ change: (inout Job) -> Void) {
        var next = job
        change(&next)
        if next != job { model.update(next) }
    }

    private var form: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    CommitTextField(title: "Name", value: job.name, prompt: "Job name") { text in
                        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return false }
                        save { $0.name = name }
                        return true
                    }
                    .labelsHidden()
                }
                LabeledContent("Script") {
                    HStack {
                        CommitTextField(title: "Script", value: job.run, prompt: "~/scripts/example.sh") { text in
                            save { $0.run = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            return true
                        }
                        .labelsHidden()
                        .font(.body.monospaced())
                        Button("Choose…") { chooseScript() }
                    }
                }
                if let note = scriptNote {
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            .disabled(broken)

            Section("Schedule") {
                Picker("Run", selection: kind) {
                    Text("Every…").tag(Kind.every)
                    Text("At a time").tag(Kind.at)
                }
                .pickerStyle(.segmented)

                switch job.schedule {
                case .every:
                    LabeledContent("Every") {
                        HStack(spacing: 6) {
                            TextField("Minutes", value: minutes, format: .number)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 56)
                            Stepper("Minutes", value: minutes, in: 1...1440)
                                .labelsHidden()
                            Text("minutes")
                        }
                    }
                    Text("Aligned to the clock: every 15 minutes means :00, :15, :30 and :45.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .at(_, let days):
                    DatePicker("At", selection: time, displayedComponents: .hourAndMinute)
                    LabeledContent("Repeat") {
                        HStack(spacing: 4) {
                            ForEach(Weekday.allCases, id: \.self) { day in
                                Toggle(day.rawValue.capitalized, isOn: dayBinding(day))
                                    .toggleStyle(.button)
                                    .controlSize(.small)
                            }
                        }
                    }
                    Text(days.isEmpty ? "No days picked, so it runs every day." : "Runs only on the days picked.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(broken)

            Section {
                Toggle("Enabled", isOn: Binding(get: { job.enabled }, set: { value in save { $0.enabled = value } }))
                Text("A paused job keeps its runs and can still be run by hand.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(broken)

            Section {
                LabeledContent("Deleting moves the job’s file to the Trash.") {
                    Button("Delete job…", role: .destructive) { model.deleteCandidate = entry }
                }
            }
        }
        .formStyle(.grouped)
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

    // MARK: Schedule bindings

    private var kind: Binding<Kind> {
        Binding(
            get: { if case .every = job.schedule { .every } else { .at } },
            set: { wanted in
                let current: Kind = { if case .every = job.schedule { .every } else { .at } }()
                guard wanted != current else { return }
                let previous = job.schedule
                let fallback: Schedule = wanted == .every ? .every(minutes: 15) : .at(TimeOfDay(hour: 9, minute: 0)!, days: [])
                save { $0.schedule = otherSchedule ?? fallback }
                otherSchedule = previous
            }
        )
    }

    private var minutes: Binding<Int> {
        Binding(
            get: { if case .every(let minutes) = job.schedule { minutes } else { 15 } },
            set: { value in save { $0.schedule = .every(minutes: min(max(value, 1), 1440)) } }
        )
    }

    private var time: Binding<Date> {
        Binding(
            get: {
                guard case .at(let time, _) = job.schedule else { return .now }
                return Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: .now) ?? .now
            },
            set: { date in
                guard case .at(_, let days) = job.schedule else { return }
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                guard let time = TimeOfDay(hour: parts.hour ?? 0, minute: parts.minute ?? 0) else { return }
                save { $0.schedule = .at(time, days: days) }
            }
        )
    }

    private func dayBinding(_ day: Weekday) -> Binding<Bool> {
        Binding(
            get: { if case .at(_, let days) = job.schedule { days.contains(day) } else { false } },
            set: { on in
                guard case .at(let time, var days) = job.schedule else { return }
                if on { days.insert(day) } else { days.remove(day) }
                // All seven is the same as none: every day.
                save { $0.schedule = .at(time, days: days.count == 7 ? [] : days) }
            }
        )
    }
}

/// The job's YAML file as it is on disk.
struct JobFilePanel: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    var body: some View {
        var lines = entry.fileText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // A file ends with a newline; that is not an extra empty line.
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        return panel(lines)
    }

    private func panel(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(entry.fileName, systemImage: "doc.text")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(entry.error == nil ? "Saved" : "Error")
                    .font(.callout)
                    .foregroundStyle(entry.error == nil ? .green : .red)
            }
            Text(Job.abbreviate(model.engine.jobs.directory) + "/")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)")
                                .foregroundStyle(.tertiary)
                                .frame(width: 18, alignment: .trailing)
                            Text(line.isEmpty ? " " : line)
                                .foregroundStyle(entry.error?.line == index + 1 ? Color.red : Color.primary)
                        }
                    }
                }
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                // Fill the box from its top left corner; a scroll view would otherwise centre short files.
                .frame(minWidth: 268, minHeight: 200, alignment: .topLeading)
            }
            .frame(height: 200)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

            if let error = entry.error {
                Text(error.description)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Reveal in Finder") { model.revealJobFile(entry) }
                Button(model.externalEditorLabel) { model.openInEditor(model.engine.jobs.fileURL(for: entry.id)) }
            }
            Text("Changes you make here are written to this file. Edits made in another editor load automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(16)
    }
}
