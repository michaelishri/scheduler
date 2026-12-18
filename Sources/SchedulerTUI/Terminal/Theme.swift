import Foundation
import SchedulerCore

/// The colours of the screens, for a terminal with a dark or a light background. They are the
/// app's own (App/Theme.swift): the same green, amber and red mean the same things.
public struct Palette: Equatable, Sendable {
    public var isDark: Bool
    public var text: Color
    public var secondary: Color
    public var faint: Color
    public var accent: Color
    public var accentText: Color
    public var onAccent: Color
    public var ok: Color
    public var fail: Color
    public var run: Color
    /// The row that is selected, in the pane that has the keys and in one that has not.
    public var selection: Color
    public var selectionIdle: Color
    /// A strip that sets something apart: the tab bar, a table's heading.
    public var band: Color
    public var line: Color
    /// The panel a run's output is shown on, and its text.
    public var panel: Color
    public var panelText: Color
    public var failFill: Color

    public static let dark = Palette(
        isDark: true,
        text: .standard, secondary: Color(hex: 0xA1A1A6), faint: Color(hex: 0x6E6E73),
        accent: Color(hex: 0x0B5FCC), accentText: Color(hex: 0x6CA8FF), onAccent: Color(hex: 0xFFFFFF),
        ok: Color(hex: 0x4CC36A), fail: Color(hex: 0xFF7B6E), run: Color(hex: 0xE9B44C),
        selection: Color(hex: 0x0B4A9E), selectionIdle: Color(hex: 0x3A3A3D),
        band: Color(hex: 0x29292C), line: Color(hex: 0x4A4A4F),
        panel: Color(hex: 0x111113), panelText: Color(hex: 0xF5F5F7), failFill: Color(hex: 0xB3261E)
    )

    public static let light = Palette(
        isDark: false,
        text: .standard, secondary: Color(hex: 0x5A5A60), faint: Color(hex: 0x8E8E93),
        accent: Color(hex: 0x0B5FCC), accentText: Color(hex: 0x0B5FCC), onAccent: Color(hex: 0xFFFFFF),
        ok: Color(hex: 0x1A7F37), fail: Color(hex: 0xB3261E), run: Color(hex: 0x8A5A00),
        selection: Color(hex: 0xC7DCF7), selectionIdle: Color(hex: 0xE1E1E6),
        band: Color(hex: 0xF0F0F3), line: Color(hex: 0xC7C7CC),
        panel: Color(hex: 0x1D1D1F), panelText: Color(hex: 0xF5F5F7), failFill: Color(hex: 0xB3261E)
    )

    /// Dark unless the terminal's background is known to be light.
    public static func detect(_ environment: [String: String]) -> Palette {
        // "foreground;background" as rxvt-style terminals set it: 7 and 15 are the light greys.
        if let last = environment["COLORFGBG"]?.split(separator: ";").last, let background = Int(last) {
            return background == 7 || background == 15 ? .light : .dark
        }
        return .dark
    }

    /// The palette for a terminal that answered with its background colour.
    public static func forBackground(red: Double, green: Double, blue: Double) -> Palette {
        0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.5 ? .light : .dark
    }

    // MARK: Styles

    public var plain: Style { Style(text) }
    public var dim: Style { Style(secondary) }
    public var title: Style { Style(text, bold: true) }

    public func color(of status: JobStatus) -> Color {
        switch status {
        case .running: run
        case .succeeded: ok
        case .failed, .fileError: fail
        case .stopped, .paused, .new: secondary
        }
    }

    public func color(of status: RunStatus) -> Color {
        switch status {
        case .running: run
        case .succeeded: ok
        case .failed: fail
        case .stopped: secondary
        }
    }
}
