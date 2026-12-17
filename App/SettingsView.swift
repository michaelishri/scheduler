import SchedulerCore
import SwiftUI

/// What the external editor choice offers, shared by the Settings window and the card on the Script tab.
@MainActor
enum ExternalEditorChoice {
    /// Tags for the menu. An app is tagged with its path.
    static let systemDefault = ""
    static let other = "other…"

    /// The standard font sizes, plus the current one if it was set to something else.
    static func sizes(_ settings: AppSettings) -> [Double] {
        let current = settings.editorFontSize
        return AppSettings.fontSizes.contains(current) ? AppSettings.fontSizes : (AppSettings.fontSizes + [current]).sorted()
    }

    /// The installed editors, plus the chosen one if it is not among them.
    static func choices(installed: [URL], settings: AppSettings) -> [URL] {
        guard let chosen = settings.externalEditorURL, !installed.contains(where: { $0.path == chosen.path }) else { return installed }
        return installed + [chosen]
    }

    static func binding(_ settings: AppSettings) -> Binding<String> {
        Binding(
            get: { settings.externalEditorPath ?? systemDefault },
            set: { value in
                switch value {
                case systemDefault: settings.externalEditorPath = nil
                case other: chooseOther(settings)
                default: settings.externalEditorPath = value
                }
            }
        )
    }

    static func chooseOther(_ settings: AppSettings) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose the app that opens scripts and job files for editing."
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            settings.externalEditorPath = url.path
        }
    }
}

/// The editor options as a standard form, for the Settings window.
struct EditorSettingsForm: View {
    @Environment(AppModel.self) private var model
    @State private var apps: [URL] = []

    var body: some View {
        @Bindable var settings = model.settings
        Section {
            Picker("Font size", selection: $settings.editorFontSize) {
                ForEach(ExternalEditorChoice.sizes(settings), id: \.self) { size in
                    Text("\(Int(size)) pt").tag(size)
                }
            }
            Picker("Tab width", selection: $settings.editorTabWidth) {
                ForEach(AppSettings.tabWidths, id: \.self) { width in
                    Text("\(width) spaces").tag(width)
                }
            }
            Picker("Appearance", selection: $settings.editorAppearance) {
                ForEach(AppSettings.Appearance.allCases) { appearance in
                    Text(appearance.label).tag(appearance)
                }
            }
            Toggle("Wrap long lines", isOn: $settings.editorWrapsLines)
            Toggle("Line numbers", isOn: $settings.editorShowsLineNumbers)
        }
        Section {
            Picker("External editor", selection: ExternalEditorChoice.binding(settings)) {
                Text("System default").tag(ExternalEditorChoice.systemDefault)
                ForEach(ExternalEditorChoice.choices(installed: apps, settings: settings), id: \.path) { app in
                    Text(ExternalEditor.name(of: app)).tag(app.path)
                }
                Divider()
                Text("Other…").tag(ExternalEditorChoice.other)
            }
            Text("The app that opens scripts and job files when you choose to edit them outside Scheduler.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { apps = ExternalEditor.candidates() }
    }
}

/// The Settings window (Scheduler > Settings…).
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettings()
            }
            Tab("Editor", systemImage: "chevron.left.forwardslash.chevron.right") {
                Form {
                    EditorSettingsForm()
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginProblem: String?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
                Toggle("Open Scheduler at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { wanted in
                        loginProblem = LoginItem.setEnabled(wanted)
                        launchAtLogin = LoginItem.isEnabled
                        if loginProblem == nil, LoginItem.needsApproval {
                            loginProblem = "Allow Scheduler under System Settings > General > Login Items to finish turning this on."
                        }
                    }
                ))
                if let loginProblem {
                    Text(loginProblem)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Jobs run only while Scheduler is open. Closing its window leaves it running; quitting stops the schedule.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent("Job files") {
                    HStack {
                        Text(Job.abbreviate(model.engine.jobs.directory))
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Reveal") { NSWorkspace.shared.open(model.engine.jobs.directory) }
                    }
                }
                LabeledContent("Run history") {
                    HStack {
                        Text(Job.abbreviate(model.engine.runs.root))
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Reveal") {
                            try? FileManager.default.createDirectory(at: model.engine.runs.root, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(model.engine.runs.root)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = LoginItem.isEnabled }
    }
}
