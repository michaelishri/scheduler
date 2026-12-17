import SchedulerCore
import SchedulerMCP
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
            Tab("MCP", systemImage: "point.3.connected.trianglepath.dotted") {
                MCPSettings()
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

/// Settings for agents that connect over MCP: the switch, how to connect, and the token.
struct MCPSettings: View {
    @Environment(AppModel.self) private var model
    /// The port as typed, until it is a usable number.
    @State private var port = ""
    @State private var askAboutToken = false
    /// The line last copied, to show a tick beside it for a moment.
    @State private var copied: String?

    var body: some View {
        @Bindable var settings = model.settings
        let service = model.mcp
        Form {
            Section {
                Toggle("Allow agents to connect (MCP)", isOn: Binding(
                    get: { settings.mcpEnabled },
                    set: { wanted in
                        settings.mcpEnabled = wanted
                        model.applyMCPSettings()
                    }
                ))
                LabeledContent("Status") {
                    Text(status(service.state))
                        .foregroundStyle(isFailure(service.state) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if service.helperConnections > 0 {
                    LabeledContent("Through the command") {
                        Text(service.helperConnections == 1 ? "1 client connected" : "\(service.helperConnections) clients connected")
                            .foregroundStyle(.secondary)
                    }
                }
                Text("A connected agent can see, run, create, change and delete your jobs. A job runs a script, so that lets it run any command as you. Connect only agents you trust.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Over HTTP, on this Mac only") {
                LabeledContent("Port") {
                    TextField("Port", text: $port)
                        .labelsHidden()
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                        .onSubmit(applyPort)
                        .accessibilityLabel("Port")
                }
                copyRow("Address", MCPService.endpoint(port: shownPort(service.state)))
                LabeledContent("Token") {
                    HStack {
                        Text(service.token.isEmpty ? "Made when MCP is first switched on" : "••••••••" + service.token.suffix(4))
                            .font(service.token.isEmpty ? .body : .callout.monospaced())
                            .foregroundStyle(.secondary)
                        if !service.token.isEmpty {
                            copyButton(service.token, label: "Copy token")
                            Button("New…") { askAboutToken = true }
                        }
                    }
                }
                Text("A client sends the token with every request, as the header “Authorization: Bearer” and then the token.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Connect a client") {
                command("Claude Code, over HTTP", Self.claudeHTTP(port: shownPort(service.state), token: service.token), secret: service.token)
                command("Claude Code, through the command", Self.claudeCommand(path: model.mcpCommandPath), secret: "")
                command("Any other client: launch this command", model.mcpCommandPath, secret: "")
                Text("The command needs no token: only programs running as you can reach it. It opens Scheduler if it is not open.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear { port = String(settings.mcpPort) }
        .confirmationDialog("Make a new token?", isPresented: $askAboutToken) {
            Button("Make New Token") { service.newToken() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clients set up with the old token stop working until they are given the new one.")
        }
    }

    static func claudeHTTP(port: Int, token: String) -> String {
        "claude mcp add --transport http scheduler \(MCPService.endpoint(port: port)) --header \"Authorization: Bearer \(token.isEmpty ? "<token>" : token)\""
    }

    static func claudeCommand(path: String) -> String {
        "claude mcp add scheduler -- \"\(path)\""
    }

    private func isFailure(_ state: MCPService.State) -> Bool {
        if case .failed = state { true } else { false }
    }

    private func status(_ state: MCPService.State) -> String {
        switch state {
        case .off: "Off"
        case .starting: "Starting…"
        case .failed(let why): why
        case .listening(let port): "Listening on 127.0.0.1:\(port)"
        }
    }

    /// The port in use, or the one that will be.
    private func shownPort(_ state: MCPService.State) -> Int {
        if case .listening(let port) = state { port } else { model.settings.mcpPort }
    }

    private func applyPort() {
        guard let number = Int(port.trimmingCharacters(in: .whitespaces)), (1024...65535).contains(number) else {
            // Not a port an app may listen on: back to the one in use.
            port = String(model.settings.mcpPort)
            return
        }
        port = String(number)
        guard number != model.settings.mcpPort else { return }
        model.settings.mcpPort = number
        model.applyMCPSettings()
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = text
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == text { copied = nil }
        }
    }

    private func copyButton(_ text: String, label: String = "Copy") -> some View {
        Button(copied == text ? "Copied" : "Copy") { copy(text) }
            .accessibilityLabel(label)
    }

    private func copyRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            HStack {
                Text(value)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                copyButton(value, label: "Copy \(title.lowercased())")
            }
        }
    }

    /// A line to paste into a terminal or a client's settings, shown on one line and copied whole.
    /// A secret in it is shown as dots.
    private func command(_ title: String, _ line: String, secret: String) -> some View {
        let shown = secret.isEmpty ? line : line.replacingOccurrences(of: secret, with: "••••••••" + secret.suffix(4))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(shown)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(shown)
            }
            Spacer(minLength: 0)
            copyButton(line, label: "Copy: \(title)")
        }
    }
}
