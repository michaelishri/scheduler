import Foundation
import SchedulerControl
import SchedulerCore

// What the pages share about typing: a page that is typed in takes the keys before they are commands.
extension TUIApp {
    /// Leaves whatever is being typed, without keeping it.
    func stopEditing() {
        formEdit = nil
        editing = false
    }

    /// The keys while text is being typed somewhere on the page. False when none is.
    func textKey(_ press: KeyPress) -> Bool { formEditKey(press) || editorKey(press) }

    func textPaste(_ text: String) -> Bool {
        if formEdit != nil {
            formEdit?.insert(text)
            return true
        }
        return editorPaste(text)
    }

    func textHints() -> [Hint]? {
        if formEdit != nil {
            return [Hint("⏎", "keep"), Hint("Esc", "cancel")] + (formItem == .script ? [Hint("Tab", "finish the path")] : [])
        }
        guard editing, focus == .detail, model.tab == .script, model.currentDocument != nil else { return nil }
        return [Hint("Ctrl-S", "save"), Hint("Ctrl-Z", "undo"), Hint("Ctrl-C", "copy"), Hint("Ctrl-V", "paste"), Hint("Esc", "done")]
    }
}
