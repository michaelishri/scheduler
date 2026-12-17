import AppKit
import UniformTypeIdentifiers

/// Opening scripts and job files in another app for editing.
@MainActor
enum ExternalEditor {
    /// Apps that would run a script instead of showing it.
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty", "org.alacritty", "com.github.wez.wezterm",
    ]

    private static func isTerminal(_ app: URL) -> Bool {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
        return terminals.contains(id)
    }

    /// The app that will open `file`: the preferred one, else the system's choice.
    ///
    /// macOS opens an executable script in Terminal, which runs it. That is never what
    /// "edit" means, so a terminal is swapped for the default plain-text editor.
    static func application(for file: URL, preferred: URL?) -> URL? {
        let workspace = NSWorkspace.shared
        if let preferred, FileManager.default.fileExists(atPath: preferred.path) { return preferred }
        if let app = workspace.urlForApplication(toOpen: file), !isTerminal(app) { return app }
        if let app = workspace.urlForApplication(toOpen: .plainText), !isTerminal(app) { return app }
        return workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
    }

    static func name(of app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    @discardableResult
    static func open(_ file: URL, preferred: URL?) -> Bool {
        guard let app = application(for: file, preferred: preferred) else { return false }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// Installed apps that can edit scripts, for the settings menu.
    static func candidates() -> [URL] {
        let workspace = NSWorkspace.shared
        var seen: Set<String> = []
        var apps: [URL] = []
        for type in [UTType.shellScript, .sourceCode, .plainText, .yaml] {
            for app in workspace.urlsForApplications(toOpen: type) where !isTerminal(app) {
                if seen.insert(app.standardizedFileURL.path).inserted { apps.append(app) }
            }
        }
        return apps.sorted { name(of: $0).localizedCaseInsensitiveCompare(name(of: $1)) == .orderedAscending }
    }
}
