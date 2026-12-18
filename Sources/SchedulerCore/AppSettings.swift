import Foundation
import Observation

/// The user's preferences, kept in UserDefaults.
@MainActor
@Observable
public final class AppSettings {
    public enum Appearance: String, CaseIterable, Sendable, Identifiable {
        case system, light, dark

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .system: "Match system"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    public static let fontSizes: [Double] = [11, 12, 13, 14, 16, 18]
    public static let tabWidths: [Int] = [2, 4, 8]
    /// The sidebar's width as designed, with its dividing line, and the narrowest it can be dragged.
    public nonisolated static let defaultSidebarWidth: Double = 256
    public nonisolated static let minSidebarWidth: Double = 200
    /// The most of the window the sidebar may take.
    public nonisolated static let maxSidebarShare: Double = 0.4
    public nonisolated static let defaultMCPPort = 47821
    /// The terminal version's sidebar, in cells: as it starts, and the narrowest it can be made.
    public nonisolated static let defaultTerminalSidebarWidth = 30
    public nonisolated static let minTerminalSidebarWidth = 22

    /// The width to show the sidebar at in a window this wide: what was asked for, within the limits.
    public nonisolated static func sidebarWidth(wanted: Double, window: Double) -> Double {
        let most = max(minSidebarWidth, (window * maxSidebarShare).rounded(.down))
        return min(max(wanted, minSidebarWidth), most)
    }

    public var showMenuBarIcon: Bool {
        didSet {
            if defaults.object(forKey: Key.menuBarIcon) as? Bool != showMenuBarIcon {
                defaults.set(showMenuBarIcon, forKey: Key.menuBarIcon)
            }
        }
    }
    public var editorFontSize: Double { didSet { defaults.set(editorFontSize, forKey: Key.fontSize) } }
    /// How wide a tab is, and how many spaces the Tab key inserts.
    public var editorTabWidth: Int { didSet { defaults.set(editorTabWidth, forKey: Key.tabWidth) } }
    public var editorWrapsLines: Bool { didSet { defaults.set(editorWrapsLines, forKey: Key.wrap) } }
    public var editorShowsLineNumbers: Bool { didSet { defaults.set(editorShowsLineNumbers, forKey: Key.lineNumbers) } }
    public var editorAppearance: Appearance { didSet { defaults.set(editorAppearance.rawValue, forKey: Key.appearance) } }
    /// The app that opens scripts and job files for editing outside Scheduler. Nil means the system's choice.
    public var externalEditorPath: String? { didSet { defaults.set(externalEditorPath, forKey: Key.externalEditor) } }
    /// The groups folded shut in the sidebar, by id. A group not listed here shows its jobs.
    public var collapsedGroups: Set<String> { didSet { defaults.set(collapsedGroups.sorted(), forKey: Key.collapsedGroups) } }
    /// How wide the sidebar was last dragged. The window shows it no wider than its own limit allows.
    public var sidebarWidth: Double { didSet { defaults.set(sidebarWidth, forKey: Key.sidebarWidth) } }
    /// The sidebar's width in the terminal version, in cells. The app does not use it.
    public var terminalSidebarWidth: Int { didSet { defaults.set(terminalSidebarWidth, forKey: Key.terminalSidebarWidth) } }
    /// Whether agents may connect over MCP. Off until switched on.
    public var mcpEnabled: Bool { didSet { defaults.set(mcpEnabled, forKey: Key.mcpEnabled) } }
    /// The port on this Mac that MCP clients connect to.
    public var mcpPort: Int { didSet { defaults.set(mcpPort, forKey: Key.mcpPort) } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// The key the menu bar preference is stored under, for views that bind to the stored value directly.
    public nonisolated static let menuBarIconKey = "showMenuBarIcon"

    private enum Key {
        static let menuBarIcon = AppSettings.menuBarIconKey
        static let fontSize = "editorFontSize"
        static let tabWidth = "editorTabWidth"
        static let wrap = "editorWrapsLines"
        static let lineNumbers = "editorShowsLineNumbers"
        static let appearance = "editorAppearance"
        static let externalEditor = "externalEditorPath"
        static let collapsedGroups = "collapsedGroups"
        static let sidebarWidth = "sidebarWidth"
        static let terminalSidebarWidth = "terminalSidebarWidth"
        static let mcpEnabled = "mcpEnabled"
        static let mcpPort = "mcpPort"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = Stored(defaults)
        showMenuBarIcon = stored.showMenuBarIcon
        editorFontSize = stored.editorFontSize
        editorTabWidth = stored.editorTabWidth
        editorWrapsLines = stored.editorWrapsLines
        editorShowsLineNumbers = stored.editorShowsLineNumbers
        editorAppearance = stored.editorAppearance
        externalEditorPath = stored.externalEditorPath
        collapsedGroups = stored.collapsedGroups
        sidebarWidth = stored.sidebarWidth
        terminalSidebarWidth = stored.terminalSidebarWidth
        mcpEnabled = stored.mcpEnabled
        mcpPort = stored.mcpPort

        // The menu bar preference can also be changed from outside this object (macOS does so when
        // the icon is dragged off the menu bar), so follow the stored value.
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFromDefaults() }
        }
    }

    /// The preferences as they are stored, with anything out of range put right.
    private struct Stored {
        var showMenuBarIcon: Bool
        var editorFontSize: Double
        var editorTabWidth: Int
        var editorWrapsLines: Bool
        var editorShowsLineNumbers: Bool
        var editorAppearance: Appearance
        var externalEditorPath: String?
        var collapsedGroups: Set<String>
        var sidebarWidth: Double
        var terminalSidebarWidth: Int
        var mcpEnabled: Bool
        var mcpPort: Int

        init(_ defaults: UserDefaults) {
            showMenuBarIcon = defaults.object(forKey: Key.menuBarIcon) as? Bool ?? true
            let size = defaults.object(forKey: Key.fontSize) as? Double ?? 12
            editorFontSize = min(max(size, 9), 28)
            let tab = defaults.object(forKey: Key.tabWidth) as? Int ?? 4
            editorTabWidth = (1...16).contains(tab) ? tab : 4
            editorWrapsLines = defaults.object(forKey: Key.wrap) as? Bool ?? false
            editorShowsLineNumbers = defaults.object(forKey: Key.lineNumbers) as? Bool ?? true
            editorAppearance = (defaults.string(forKey: Key.appearance)).flatMap(Appearance.init(rawValue:)) ?? .system
            externalEditorPath = defaults.string(forKey: Key.externalEditor)
            collapsedGroups = Set(defaults.stringArray(forKey: Key.collapsedGroups) ?? [])
            let width = defaults.object(forKey: Key.sidebarWidth) as? Double ?? AppSettings.defaultSidebarWidth
            sidebarWidth = width.isFinite ? max(width, AppSettings.minSidebarWidth) : AppSettings.defaultSidebarWidth
            let cells = defaults.object(forKey: Key.terminalSidebarWidth) as? Int ?? AppSettings.defaultTerminalSidebarWidth
            terminalSidebarWidth = min(max(cells, AppSettings.minTerminalSidebarWidth), 200)
            mcpEnabled = defaults.object(forKey: Key.mcpEnabled) as? Bool ?? false
            let port = defaults.object(forKey: Key.mcpPort) as? Int ?? AppSettings.defaultMCPPort
            mcpPort = (1024...65535).contains(port) ? port : AppSettings.defaultMCPPort
        }
    }

    /// Reads every preference again: another copy of Scheduler changed them (the app and the terminal
    /// version share them). Only what differs is touched, so nothing is redrawn or stored for no reason.
    public func reload() {
        defaults.synchronize()
        let stored = Stored(defaults)
        if showMenuBarIcon != stored.showMenuBarIcon { showMenuBarIcon = stored.showMenuBarIcon }
        if editorFontSize != stored.editorFontSize { editorFontSize = stored.editorFontSize }
        if editorTabWidth != stored.editorTabWidth { editorTabWidth = stored.editorTabWidth }
        if editorWrapsLines != stored.editorWrapsLines { editorWrapsLines = stored.editorWrapsLines }
        if editorShowsLineNumbers != stored.editorShowsLineNumbers { editorShowsLineNumbers = stored.editorShowsLineNumbers }
        if editorAppearance != stored.editorAppearance { editorAppearance = stored.editorAppearance }
        if externalEditorPath != stored.externalEditorPath { externalEditorPath = stored.externalEditorPath }
        if collapsedGroups != stored.collapsedGroups { collapsedGroups = stored.collapsedGroups }
        if sidebarWidth != stored.sidebarWidth { sidebarWidth = stored.sidebarWidth }
        if terminalSidebarWidth != stored.terminalSidebarWidth { terminalSidebarWidth = stored.terminalSidebarWidth }
        if mcpEnabled != stored.mcpEnabled { mcpEnabled = stored.mcpEnabled }
        if mcpPort != stored.mcpPort { mcpPort = stored.mcpPort }
    }

    /// Hands what was changed here to the system's store now, so that a copy told to read the
    /// preferences again finds it there.
    public func flush() {
        defaults.synchronize()
    }

    private func refreshFromDefaults() {
        let stored = defaults.object(forKey: Key.menuBarIcon) as? Bool ?? true
        if stored != showMenuBarIcon { showMenuBarIcon = stored }
    }

    public var externalEditorURL: URL? {
        externalEditorPath.map { URL(fileURLWithPath: $0) }
    }
}
