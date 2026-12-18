import Foundation
import SchedulerControl
import SchedulerCore

extension TUIApp {
    /// A key and what it does, for the bottom line.
    struct Hint {
        var key: String
        var label: String

        init(_ key: String, _ label: String) {
            self.key = key
            self.label = label
        }
    }

    /// The bottom line: the keys that matter where the keys are now, and who runs the jobs.
    func drawKeyBar(_ area: Rect) {
        frame.fill(area, " ", style: colorless ? .plain : Style(palette.secondary, on: palette.band))
        let base = colorless ? Style.plain : Style(palette.secondary, on: palette.band)
        let keyStyle = colorless ? Style(bold: true) : Style(palette.text, on: palette.band, bold: true)
        // Who runs the jobs is said at the far end, in full while there is room.
        var status = model.connectionLine
        var noticed = false
        if let notice, notice.until > Date() {
            status = notice.text
            noticed = true
        }
        let statusWidth = Cells.width(of: status)
        let showsStatus = area.width >= statusWidth + 30
        let limit = area.maxX - 1 - (showsStatus ? statusWidth + 2 : 0)
        if showsStatus {
            var color: Color = switch model.keeper.phase {
            case .owner, .client: palette.secondary
            default: palette.run
            }
            if noticed { color = palette.ok }
            put(status, area.maxX - 1 - statusWidth, area.y, base.with { $0.foreground = color }, in: area)
        }
        // The last two (help and quit) always show; the others fill what room is left, in order.
        let all = hints()
        let last = all.suffix(all.count > 2 ? 2 : 0)
        func width(_ hint: Hint) -> Int { Cells.width(of: hint.key) + 1 + Cells.width(of: hint.label) + 2 }
        let reserved = last.reduce(0) { $0 + width($1) }
        var x = area.x + 1
        func draw(_ hint: Hint) {
            x = put(hint.key, x, area.y, keyStyle, in: area)
            x = put(" " + hint.label, x, area.y, base, in: area) + 2
        }
        for hint in all.dropLast(last.count) {
            guard x + width(hint) - 2 <= limit - reserved else { break }
            draw(hint)
        }
        for hint in last where x + width(hint) - 2 <= limit { draw(hint) }
    }

    /// The keys worth showing right now, the most useful first: the line is cut where it runs out.
    func hints() -> [Hint] {
        if let hints = dialogHints() { return hints }
        if showsHelp { return [Hint("any key", "close")] }
        if showsSettings { return settingsHints() }
        if let hints = textHints() { return hints }
        var hints: [Hint] = []
        switch focus {
        case .sidebar:
            hints += [Hint("↑↓", "move"), Hint("⏎", "open")]
        case .detail:
            hints += detailHints()
        }
        hints += jobHints()
        hints += [Hint("Tab", focus == .sidebar ? "main pane" : "sidebar"), Hint("?", "help"), Hint("q", "quit")]
        return hints
    }

    /// Every key, on one screen.
    func drawHelp() {
        let sections: [(String, [(String, String)])] = [
            ("Moving", [
                ("↑ ↓", "Move in the list"), ("← →", "Fold or unfold a group; go to the main pane"),
                ("Tab", "Switch between the sidebar and the main pane"), ("g  a", "List by Groups or by Activity"),
                ("1 2 3 4", "Runs, Output, Script, Configuration"), ("<  >", "Make the sidebar narrower or wider"),
            ]),
            ("Jobs", [
                ("r", "Run now"), ("s", "Stop"), ("Space", "Pause or resume"), ("n", "New job"),
                ("c", "Rename"), ("m", "Move to a group"), ("d", "Delete"), ("e", "Open the script in your editor"),
                ("E", "Open the job file in your editor"), ("o", "Show the script in Finder"),
            ]),
            ("Groups", [
                ("R", "Run all in order"), ("T", "Run all together"), ("N", "New group"),
                ("K  J", "Move a job up or down in its group"),
            ]),
            ("Output and script", [
                ("[  ]", "Older or newer run"), ("f", "Follow the newest output"), ("y", "Copy the output"),
                ("⏎", "Edit the script"), ("Ctrl-S", "Save the script"), ("Esc", "Leave the editor"),
            ]),
            ("Scheduler", [
                (",", "Settings"), ("Ctrl-R", "Read the job files again"), ("?", "This help"), ("q", "Quit"),
            ]),
        ]
        coverEverything()
        let area = frame.bounds.inset(left: 2, top: 1, right: 2, bottom: 2)
        frame.fill(frame.bounds.inset(bottom: 1), " ", style: palette.plain)
        put("Scheduler: keys", area.x, area.y, palette.title, in: area)
        // Two columns when there is room for them, one otherwise.
        let columns = area.width >= 96 ? 2 : 1
        let columnWidth = area.width / columns
        var column = 0, y = area.y + 2
        let total = sections.reduce(0) { $0 + $1.1.count + 2 }
        let perColumn = columns == 1 ? Int.max : (total + 1) / 2 + 2
        var used = 0
        for (title, keys) in sections {
            if columns > 1, column == 0, used > 0, used + keys.count + 2 > perColumn {
                column = 1
                y = area.y + 2
            }
            let x = area.x + column * columnWidth
            put(title, x, y, Style(palette.secondary, bold: true), in: area)
            y += 1
            for (key, what) in keys {
                put(key, x + 1, y, Style(palette.accentText, bold: true), in: area)
                fitted(what, x + 11, y, width: columnWidth - 13, palette.plain, in: area)
                y += 1
            }
            y += 1
            used += keys.count + 2
        }
        on(frame.bounds, "help") { [weak self] _ in self?.showsHelp = false }
    }
}
