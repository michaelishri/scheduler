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
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showMenuBarIcon = defaults.object(forKey: Key.menuBarIcon) as? Bool ?? true
        let size = defaults.object(forKey: Key.fontSize) as? Double ?? 12
        editorFontSize = min(max(size, 9), 28)
        let tab = defaults.object(forKey: Key.tabWidth) as? Int ?? 4
        editorTabWidth = (1...16).contains(tab) ? tab : 4
        editorWrapsLines = defaults.object(forKey: Key.wrap) as? Bool ?? false
        editorShowsLineNumbers = defaults.object(forKey: Key.lineNumbers) as? Bool ?? true
        editorAppearance = (defaults.string(forKey: Key.appearance)).flatMap(Appearance.init(rawValue:)) ?? .system
        externalEditorPath = defaults.string(forKey: Key.externalEditor)

        // The menu bar preference can also be changed from outside this object (macOS does so when
        // the icon is dragged off the menu bar), so follow the stored value.
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFromDefaults() }
        }
    }

    private func refreshFromDefaults() {
        let stored = defaults.object(forKey: Key.menuBarIcon) as? Bool ?? true
        if stored != showMenuBarIcon { showMenuBarIcon = stored }
    }

    public var externalEditorURL: URL? {
        externalEditorPath.map { URL(fileURLWithPath: $0) }
    }
}
