import Foundation
import SchedulerControl
import SchedulerCore

// Parts of the screens that are still to come: the Script and Configuration tabs, and Settings.
extension TUIApp {
    func drawScript(_ entry: JobEntry, _ area: Rect) {
        put("The script is shown here.", area.x, area.y, palette.dim, in: area)
    }

    func drawConfiguration(_ entry: JobEntry, _ area: Rect) {
        put("The job's settings are shown here.", area.x, area.y, palette.dim, in: area)
    }

    func scriptKey(_ press: KeyPress, _ entry: JobEntry) -> Bool { false }
    func configurationKey(_ press: KeyPress, _ entry: JobEntry) -> Bool { false }
    func scriptHints() -> [Hint] { [] }
    func stopEditing() {}
    func textKey(_ press: KeyPress) -> Bool { false }
    func textPaste(_ text: String) -> Bool { false }
    func textHints() -> [Hint]? { nil }
    func openSettings() {}
    func makeNewToken() {}
}
