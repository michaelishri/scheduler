import Foundation
import SchedulerControl
import SchedulerCore

// Parts of the screens that are still to come: the Script tab and Settings.
extension TUIApp {
    func drawScript(_ entry: JobEntry, _ area: Rect) {
        put("The script is shown here.", area.x, area.y, palette.dim, in: area)
    }

    func scriptKey(_ press: KeyPress, _ entry: JobEntry) -> Bool { false }
    func scriptHints() -> [Hint] { [] }
    /// Leaves whatever is being typed, without keeping it.
    func stopEditing() {
        formEdit = nil
    }

    /// The keys while text is being typed somewhere on the page. False when none is.
    func textKey(_ press: KeyPress) -> Bool { formEditKey(press) }

    func textPaste(_ text: String) -> Bool {
        guard formEdit != nil else { return false }
        formEdit?.insert(text)
        return true
    }

    func textHints() -> [Hint]? {
        guard formEdit != nil else { return nil }
        return [Hint("⏎", "keep"), Hint("Esc", "cancel")] + (formItem == .script ? [Hint("Tab", "finish the path")] : [])
    }
    func openSettings() {}
    func makeNewToken() {}
}
