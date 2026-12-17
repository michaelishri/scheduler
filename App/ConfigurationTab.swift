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

    private enum Kind: Hashable { case at, every }
    private enum Repeat: Hashable { case daily, weekdays, weekends, custom }

    /// True once "Custom…" was picked, so the day buttons stay up while days are being chosen.
    @State private var pickingDays = false

    /// The other kind of schedule, kept so switching back and forth loses nothing.
    @State private var otherSchedule: Schedule?

    private var job: Job { entry.job }
    /// With no valid settings at all there is nothing sensible to edit. With a broken file but valid
    /// earlier settings, the form shows those, and a change here writes a good file again.
    private var broken: Bool { entry.error != nil && !entry.hasValidSettings }

    var body: some View {
        ScrollView {
            SplitColumns {
                form
                    .frame(maxWidth: 480, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                JobFilePanel(entry: entry)
                    .frame(maxWidth: 460, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(24)
        }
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

                VStack(alignment: .leading, spacing: 8) {
                    label("Schedule")
                    SegmentedTrack(items: [Kind.at, Kind.every], selection: kind) { kind in
                        Text(kind == .at ? "At a time" : "Every…")
                    }
                    switch job.schedule {
                    case .every(let minutes):
                        HStack(spacing: 8) {
                            Text("Every")
                            CommitTextField(title: "Minutes", value: String(minutes)) { text in
                                guard let value = Int(text.trimmingCharacters(in: .whitespaces)), value >= 1 else { return false }
                                save { $0.schedule = .every(minutes: min(value, 1440)) }
                                return true
                            }
                            .frame(width: 68)
                            Text("minutes")
                        }
                        .frame(minHeight: 30)
                        .help("Runs line up with the clock: every 15 minutes means :00, :15, :30 and :45.")
                    case .at(let time, let days):
                        HStack(spacing: 8) {
                            Text("At")
                                .fixedSize()
                            TimeBox(time: time) { time in
                                save { $0.schedule = .at(time, days: days) }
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
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        label("Enabled")
                        Switch(label: "Enabled", isOn: Binding(get: { job.enabled }, set: { value in save { $0.enabled = value } }))
                    }
                    caption("A paused job keeps its runs and can still be run by hand.")
                }
            }
            .disabled(broken)
            .opacity(broken ? 0.55 : 1)

            VStack(spacing: 16) {
                Rectangle().fill(Theme.cardBorder).frame(height: 1)
                HStack(spacing: 0) {
                    caption("Deleting moves the job’s file to the Trash.")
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
                case .daily: save { $0.schedule = .at(time, days: []) }
                case .weekdays: save { $0.schedule = .at(time, days: Weekday.weekdays) }
                case .weekends: save { $0.schedule = .at(time, days: Weekday.weekend) }
                case .custom: break
                }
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
                pickingDays = true
                save { $0.schedule = .at(time, days: days.count == 7 ? [] : days) }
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

/// The job's YAML file as it is on disk.
struct JobFilePanel: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry

    /// 1.7 times the 12 pt font, as in the design.
    private static let lineHeight: CGFloat = 20.4

    private var lines: [String] {
        var lines = entry.fileText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // A file ends with a newline; that is not an extra empty line.
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Splits "name: value" so the key can be coloured. Comments and odd lines stay whole.
    private func parts(_ line: String) -> (key: String, value: String) {
        guard !line.hasPrefix("#"), !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") else { return ("", line) }
        let end = line.index(after: colon)
        return (String(line[..<end]), String(line[end...]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(entry.fileName)
                        .font(Theme.mono(13, weight: .bold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .line()
                    Spacer()
                    Text(entry.error == nil ? "Saved" : "Error")
                        .font(Theme.label)
                        .foregroundStyle(entry.error == nil ? Theme.ok : Theme.fail)
                }
                Text(Job.abbreviate(model.engine.jobs.directory) + "/")
                    .font(Theme.mono())
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .line(12)
            }

            // Short files show whole; long lines and long files scroll inside the card.
            GeometryReader { area in
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            let piece = parts(line)
                            HStack(alignment: .center, spacing: 0) {
                                Text("\(index + 1)")
                                    .foregroundStyle(Theme.secondary)
                                    .frame(width: 22, alignment: .trailing)
                                    .padding(.trailing, 12)
                                Text("\(Text(piece.key).foregroundStyle(Theme.accentText))\(Text(piece.value).foregroundStyle(Theme.text))")
                                    .fixedSize()
                            }
                            .frame(height: Self.lineHeight)
                            .padding(.trailing, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(entry.error?.line == index + 1 ? Theme.errorBackground : Color.clear)
                        }
                    }
                    .font(Theme.mono())
                    .textSelection(.enabled)
                    .padding(.vertical, 12)
                    .frame(minWidth: area.size.width, minHeight: area.size.height, alignment: .topLeading)
                }
            }
            .frame(height: min(CGFloat(max(lines.count, 1)) * Self.lineHeight + 24, 304))
            // The border sits around the text, not over it.
            .padding(1)
            .background(Theme.cardHeader)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder))

            if let error = entry.error {
                Text(error.description)
                    .font(Theme.label)
                    .foregroundStyle(Theme.fail)
                    .paragraph(12)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Reveal in Finder") { model.revealJobFile(entry) }
                    .buttonStyle(OutlineButtonStyle())
                Button(model.externalEditorLabel) { model.openInEditor(model.engine.jobs.fileURL(for: entry.id)) }
                    .buttonStyle(OutlineButtonStyle())
            }
            Text("Changes you make here are written to this file. Edits made in another editor load automatically.")
                .font(Theme.caption)
                .foregroundStyle(Theme.secondary)
                .paragraph(12)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
