import Foundation
import SchedulerControl
import SchedulerCore

/// A script open in the editor: its text as lines, where the cursor is, and what part is in view.
struct EditorState {
    var buffer = EditorBuffer()
    /// The document's text as the buffer last had it. When they differ, the file was read again.
    var synced: String?
    /// The first row in view: a line, and which of its rows when the line is wrapped.
    var topLine = 0
    var topRow = 0
    /// How far the text is moved left when lines are not wrapped.
    var left = 0
    /// Set when the cursor moved: the next drawing brings it into view.
    var followsCursor = true
    var version = 0
    var tokens: [Highlighter.Token] = []
    var tokenVersion = -1
}

extension TUIApp {
    private func language(_ document: ScriptDocument) -> ScriptLanguage {
        ScriptLanguage.detect(text: document.text, fileName: document.url.lastPathComponent)
    }

    /// The editor for a document, with its lines brought up to date when the file was read again.
    private func editor(for document: ScriptDocument) -> EditorState {
        var state = editors[document.url.path] ?? EditorState()
        if state.synced != document.text {
            if state.synced == nil { state.buffer = EditorBuffer(document.text) } else { state.buffer.load(document.text) }
            state.synced = document.text
            state.version += 1
            state.followsCursor = true
        }
        state.buffer.tabWidth = settings.editorTabWidth
        editors[document.url.path] = state
        return state
    }

    /// Changes the text through the buffer and hands the result to the document.
    private func edit(_ document: ScriptDocument, _ change: (inout EditorBuffer) -> Void) {
        var state = editor(for: document)
        let before = state.buffer.lines
        change(&state.buffer)
        state.followsCursor = true
        if state.buffer.lines != before {
            let text = state.buffer.text
            state.synced = text
            state.version += 1
            editors[document.url.path] = state
            document.text = text
        } else {
            editors[document.url.path] = state
        }
    }

    /// Moves the cursor or the selection, which changes no text.
    private func move(_ document: ScriptDocument, _ change: (inout EditorBuffer) -> Void) {
        var state = editor(for: document)
        change(&state.buffer)
        state.followsCursor = true
        editors[document.url.path] = state
    }

    func drawScript(_ entry: JobEntry, _ area: Rect) {
        guard entry.job.scriptURL != nil else {
            editing = false
            put("No script chosen", area.x, area.y, palette.title, in: area)
            var y = area.y + 2
            for line in wrap("Choose the script this job runs on the Configuration tab. A path with no file yet is fine: write the script here and Save creates it.", width: min(area.width, 64)) {
                put(line, area.x, y, palette.dim, in: area)
                y += 1
            }
            button("Open Configuration", id: "script:configure", x: area.x, y: y + 1, in: area) { [weak self] in self?.show(tab: .configuration) }
            return
        }
        guard let document = model.document(for: entry) else {
            // Opened on the way out of this drawing, which is then done again with it.
            let model = model
            DispatchQueue.main.async { MainActor.assumeIsolated { model.openDocument(for: entry) } }
            return
        }
        let name = document.url.lastPathComponent
        var y = area.y

        // What it is, whether it is saved, and the two things to do about that.
        let info: String
        if !document.isEditable {
            info = "Not shown"
        } else if document.text.isEmpty {
            info = "Empty script"
        } else {
            var lines = document.text.split(separator: "\n", omittingEmptySubsequences: false).count
            if document.text.hasSuffix("\n") { lines -= 1 }
            info = "\(ScriptLanguage.displayName(text: document.text, fileName: name)) · \(lines) \(lines == 1 ? "line" : "lines")"
        }
        if !document.isEditable {
            put(info, area.x, y, palette.dim, in: area)
        } else {
            let status: (String, Color) = document.isDirty ? ("Edited", palette.run) : !document.exists ? ("Not saved yet", palette.run) : ("Saved", palette.ok)
            // In a narrow pane the state of the edits matters more than what kind of script it is.
            let room = area.width - buttonWidth("Save") - buttonWidth("Revert") - 2
            var x = area.x
            if Cells.width(of: info) + 2 + Cells.width(of: status.0) + 2 <= room {
                x = put(info, x, y, palette.dim, in: area) + 2
            }
            put("● \(status.0)", x, y, Style(status.1, bold: true), in: area)
            var right = area.maxX
            for (title, enabled, action) in [
                ("Save", document.canSave, { [weak self] in self?.saveScript() } as () -> Void),
                ("Revert", document.canRevert, { [weak self] in self?.askToRevert() } as () -> Void),
            ] {
                right -= buttonWidth(title)
                if enabled {
                    button(title, id: "script:\(title)", x: right, y: y, kind: title == "Save" ? .primary : .plain, in: area, action: action)
                } else {
                    put(" \(title) ", right, y, Style(palette.faint), in: area)
                }
                right -= 1
            }
        }
        y += 1

        if let conflict = document.conflict {
            let changed = conflict == .changedOnDisk
            put("! \(name) \(changed ? "changed on disk" : "is missing")", area.x, y, Style(palette.run, bold: true), in: area)
            y += 1
            let detail = changed
                ? "Another app saved this file while you were editing. Your unsaved edits are still here."
                : "The file was moved or deleted. Save puts it back with the text shown here. Until then, runs of this job fail."
            for line in wrap(detail, width: area.width - 2).prefix(3) {
                put(line, area.x + 2, y, palette.plain, in: area)
                y += 1
            }
            if changed {
                let end = button("Keep my edits (m)", id: "script:keep", x: area.x + 2, y: y, in: area) { document.keepMine() }
                button("Use version on disk (v)", id: "script:disk", x: end + 1, y: y, in: area) { document.useDiskVersion() }
                y += 1
            }
        }

        if let why = document.unreadable {
            editing = false
            put("This file cannot be edited here", area.x, y + 1, palette.title, in: area)
            var line = y + 3
            for text in wrap(why, width: min(area.width, 60)) {
                put(text, area.x, line, palette.dim, in: area)
                line += 1
            }
            button("Open in editor", id: "script:open", x: area.x, y: line + 1, in: area) { [weak self] in self?.openInEditor(document.url) }
            return
        }

        // The note under the editor shows while there is room to spare.
        let note = wrap("Save writes the script file. Runs always use the saved version, so a half-finished edit never runs.", width: area.width)
        var height = area.maxY - y
        let showsNote = height >= note.count + 8
        if showsNote {
            height -= note.count
            for (index, line) in note.enumerated() { put(line, area.x, y + height + index, palette.dim, in: area) }
        }
        drawEditor(document, Rect(x: area.x, y: y, width: area.width, height: height))
    }

    // MARK: The editor

    private func drawEditor(_ document: ScriptDocument, _ area: Rect) {
        guard area.height > 0, area.width > 8 else { return }
        var state = editor(for: document)
        let count = state.buffer.lines.count
        let gutter = settings.editorShowsLineNumbers ? max(String(count).count, 2) + 2 : 0
        let text = Rect(x: area.x + gutter, y: area.y, width: area.width - gutter - 1, height: area.height)
        state.buffer.wrapWidth = settings.editorWrapsLines ? text.width : nil
        editorSize = (text.width, text.height)
        let buffer = state.buffer

        // Bring the cursor into view when it moved; keep what is in view real when lines went away.
        state.topLine = min(state.topLine, count - 1)
        state.topRow = min(state.topRow, buffer.rowStarts(of: state.topLine).count - 1)
        if state.followsCursor {
            let cursorRow = buffer.row(of: buffer.cursor)
            if buffer.cursor.line < state.topLine || (buffer.cursor.line == state.topLine && cursorRow < state.topRow) {
                (state.topLine, state.topRow) = (buffer.cursor.line, cursorRow)
            } else {
                // Rows from the top of the view down to the cursor's.
                var distance = cursorRow - state.topRow
                var line = state.topLine
                while line < buffer.cursor.line, distance < text.height + 1 {
                    distance += buffer.rowStarts(of: line).count
                    line += 1
                }
                if line < buffer.cursor.line {
                    // Far below: put the cursor's row at the bottom.
                    (state.topLine, state.topRow) = (buffer.cursor.line, cursorRow)
                    (state.topLine, state.topRow) = stepped(buffer, state.topLine, state.topRow, by: -(text.height - 1))
                } else if distance >= text.height {
                    (state.topLine, state.topRow) = stepped(buffer, state.topLine, state.topRow, by: distance - text.height + 1)
                }
            }
            if buffer.wrapWidth == nil {
                let cell = buffer.cell(of: buffer.cursor)
                if cell < state.left { state.left = cell }
                if cell >= state.left + text.width { state.left = cell - text.width + 1 }
            } else {
                state.left = 0
            }
            state.followsCursor = false
        }
        if buffer.wrapWidth != nil { state.left = 0 }

        // Colours, worked out again only when the text changed.
        if state.tokenVersion != state.version {
            state.tokens = Highlighter.tokens(in: buffer.text, language: language(document))
            state.tokenVersion = state.version
        }
        editors[document.url.path] = state

        // Where each line starts in the whole text, as the colours count it.
        let ending = buffer.lineEnding.utf16.count
        var lineStart = 0
        for line in 0..<state.topLine { lineStart += buffer.lines[line].utf16.count + ending }
        var token = firstToken(state.tokens, endingAfter: lineStart)
        let selection = buffer.selection
        let plain = palette.plain
        let numberStyle = Style(palette.faint)
        var line = state.topLine, row = state.topRow
        var y = text.y
        while y < text.maxY, line < count {
            let content = buffer.lines[line]
            let starts = buffer.rowStarts(of: line)
            if settings.editorShowsLineNumbers, row == 0 {
                let number = String(line + 1)
                let current = line == buffer.cursor.line && editing
                put(number, area.x + gutter - 2 - number.count, y, current ? Style(palette.text, bold: true) : numberStyle, in: area)
            }
            // The kind of each unit of the line, from the tokens that reach into it.
            let units = content.utf16.count
            var kinds = [Highlighter.Kind?](repeating: nil, count: units)
            var index = token
            while index < state.tokens.count, state.tokens[index].range.location < lineStart + units {
                let range = state.tokens[index].range
                let from = max(range.location - lineStart, 0), to = min(range.location + range.length - lineStart, units)
                if from < to { for unit in from..<to { kinds[unit] = state.tokens[index].kind } }
                if range.location + range.length > lineStart + units { break }
                index += 1
            }
            // Draw this line's rows from the one in view.
            var column = 0, unit = 0, cell = 0
            var rowIndex = 0
            for character in content {
                if rowIndex + 1 < starts.count, column == starts[rowIndex + 1] {
                    rowIndex += 1
                    cell = 0
                }
                let step = Cells.advance(character, at: cell, tab: buffer.tabWidth)
                if rowIndex >= row {
                    let rowY = y + rowIndex - row
                    if rowY >= text.maxY { break }
                    var style = plain
                    if let kind = kinds[unit] {
                        style = Style(color(of: kind), italic: kind == .comment)
                    }
                    let position = EditorBuffer.Position(line: line, column: column)
                    let selected = selection.map { $0.contains(position) } ?? false
                    if selected { style = selectedText(style) }
                    let x = text.x + cell - state.left
                    if character == "\t" {
                        if selected { frame.fill(Rect(x: x, y: rowY, width: step, height: 1).intersection(text), " ", style: style) }
                    } else {
                        put(String(character), x, rowY, style, in: text)
                    }
                }
                cell += step
                column += 1
                unit += character.utf16.count
            }
            // A selection that runs past the end of the line shows one cell for the line break.
            if let selection, selection.contains(EditorBuffer.Position(line: line, column: content.count)), starts.count - 1 >= row {
                let rowY = y + starts.count - 1 - row
                let x = text.x + (starts.count - 1 == rowIndex ? cell : 0) - state.left
                if rowY < text.maxY { frame.fill(Rect(x: x, y: rowY, width: 1, height: 1).intersection(text), " ", style: selectedText(plain)) }
            }
            y += starts.count - row
            row = 0
            lineStart += units + ending
            // A token that carries on into the next line (a string over several lines) is looked at again there.
            token = index
            line += 1
        }

        // The cursor, while typing here.
        if editing, focus == .detail {
            let cursor = buffer.cursor
            let rows = rowsBetween(buffer, state.topLine, state.topRow, cursor.line, buffer.row(of: cursor), limit: text.height)
            let x = text.x + buffer.cell(of: cursor) - state.left
            if let rows, rows < text.height, x >= text.x, x <= text.maxX { frame.cursor = Point(min(x, area.maxX - 1), text.y + rows) }
        }
        // How far through a long script the view is.
        let total = count
        if total > text.height, area.height > 1 {
            let at = area.y + Int((Double(state.topLine) / Double(max(total - 1, 1)) * Double(area.height - 1)).rounded())
            put("▐", area.maxX - 1, at, Style(palette.faint), in: area)
        }

        let path = document.url.path
        on(area, "editor") { [weak self] mouse in
            guard let self else { return }
            focus = .detail
            editing = true
            guard let place = self.place(at: mouse.at, text, path) else { return }
            move(document) { buffer in
                if self.clickCount >= 2 { buffer.selectWord(at: place) } else { buffer.moveTo(place, selecting: mouse.modifiers.contains(.shift)) }
            }
        }
        onDrag("editor") { [weak self] point in
            guard let self, let place = self.place(at: point, text, path) else { return }
            move(document) { $0.moveTo(place, selecting: true) }
        }
        onWheel(area) { [weak self] direction in self?.scrollEditor(path, by: direction * 3) }
    }

    private func color(of kind: Highlighter.Kind) -> Color {
        switch kind {
        case .comment: palette.secondary
        case .string: palette.isDark ? Color(hex: 0x8DDB8C) : Color(hex: 0x1A7F37)
        case .keyword: palette.isDark ? Color(hex: 0xC9A5F7) : Color(hex: 0x7B2FA6)
        case .variable: palette.isDark ? Color(hex: 0xF0B866) : Color(hex: 0x9A5200)
        // The design leaves numbers in the text colour.
        case .number: palette.text
        }
    }

    private func selectedText(_ style: Style) -> Style {
        style.with {
            if colorless { $0.inverse = true } else { $0.background = palette.selection }
        }
    }

    /// The first token that ends after a place in the text.
    private func firstToken(_ tokens: [Highlighter.Token], endingAfter offset: Int) -> Int {
        var low = 0, high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if tokens[middle].range.location + tokens[middle].range.length <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// A row some rows above or below another, stopping at the first and the last.
    private func stepped(_ buffer: EditorBuffer, _ line: Int, _ row: Int, by rows: Int) -> (Int, Int) {
        var line = line, row = row, left = rows
        while left > 0 {
            if row + 1 < buffer.rowStarts(of: line).count {
                row += 1
            } else if line + 1 < buffer.lines.count {
                line += 1
                row = 0
            } else {
                break
            }
            left -= 1
        }
        while left < 0 {
            if row > 0 {
                row -= 1
            } else if line > 0 {
                line -= 1
                row = buffer.rowStarts(of: line).count - 1
            } else {
                break
            }
            left += 1
        }
        return (line, row)
    }

    /// How many rows one row is below another, or nil when it is above it or more than `limit` away.
    private func rowsBetween(_ buffer: EditorBuffer, _ fromLine: Int, _ fromRow: Int, _ toLine: Int, _ toRow: Int, limit: Int) -> Int? {
        guard toLine > fromLine || (toLine == fromLine && toRow >= fromRow) else { return nil }
        if toLine == fromLine { return toRow - fromRow }
        var rows = buffer.rowStarts(of: fromLine).count - fromRow
        var line = fromLine + 1
        while line < toLine {
            rows += buffer.rowStarts(of: line).count
            if rows > limit { return nil }
            line += 1
        }
        return rows + toRow
    }

    /// The place in the text under a cell of the editor.
    private func place(at point: Point, _ text: Rect, _ path: String) -> EditorBuffer.Position? {
        guard let state = editors[path] else { return nil }
        let buffer = state.buffer
        let (line, row) = stepped(buffer, state.topLine, state.topRow, by: max(point.y - text.y, 0))
        // Below the last line: its end.
        let rows = rowsBetween(buffer, state.topLine, state.topRow, line, row, limit: text.height + 1) ?? 0
        if point.y - text.y > rows { return EditorBuffer.Position(line: line, column: buffer.lines[line].count) }
        let cell = max(point.x - text.x, 0) + state.left
        return EditorBuffer.Position(line: line, column: buffer.column(line: line, row: row, cell: cell))
    }

    private func scrollEditor(_ path: String, by rows: Int) {
        guard var state = editors[path] else { return }
        (state.topLine, state.topRow) = stepped(state.buffer, state.topLine, state.topRow, by: rows)
        // Not past the point where the last line is at the top.
        state.followsCursor = false
        editors[path] = state
    }

    // MARK: Saving

    func saveScript() {
        guard let document = model.currentDocument, document.canSave else { return }
        model.save(document)
        if !document.isDirty, model.alertMessage == nil { flash("Saved \(document.url.lastPathComponent)") }
    }

    func askToRevert() {
        guard let document = model.currentDocument, document.canRevert else { return }
        localDialog = .revert(document.url.path)
    }

    // MARK: Keys

    /// The keys of the Script tab while the text is not being typed in.
    func scriptKey(_ press: KeyPress, _ entry: JobEntry) -> Bool {
        guard let document = model.document(for: entry), document.isEditable else {
            if press.key == .left {
                focus = .sidebar
                return true
            }
            return false
        }
        switch (press.key, press.modifiers) {
        case (.enter, _), (.character("i"), []):
            editing = true
            move(document) { _ in }
        case (.character("s"), .control):
            saveScript()
        case (.character("X"), _):
            askToRevert()
        case (.character("m"), []) where document.conflict == .changedOnDisk:
            document.keepMine()
        case (.character("v"), []) where document.conflict == .changedOnDisk:
            document.useDiskVersion()
        case (.up, []), (.character("k"), []): scrollEditor(document.url.path, by: -1)
        case (.down, []), (.character("j"), []): scrollEditor(document.url.path, by: 1)
        case (.pageUp, _): scrollEditor(document.url.path, by: -max(editorSize.height - 1, 1))
        case (.pageDown, _): scrollEditor(document.url.path, by: max(editorSize.height - 1, 1))
        case (.left, []):
            focus = .sidebar
        default:
            return false
        }
        return true
    }

    /// The keys while the script is being typed in. False when it is not.
    func editorKey(_ press: KeyPress) -> Bool {
        guard editing else { return false }
        guard focus == .detail, model.tab == .script, let document = model.currentDocument, document.isEditable else {
            editing = false
            return false
        }
        let selecting = press.modifiers.contains(.shift)
        let page = max(editorSize.height - 1, 1)
        if let character = press.typed {
            edit(document) { $0.insert(String(character)) }
            return true
        }
        switch (press.key, press.modifiers.subtracting(.shift)) {
        case (.escape, _):
            editing = false
            move(document) { $0.clearSelection() }
        case (.character("s"), .control): saveScript()
        // Quitting is asked for as anywhere else, and asks about the edits.
        case (.character("q"), .control): return false
        case (.enter, _): edit(document) { $0.newline() }
        case (.tab, _):
            if selecting { edit(document) { $0.backTab() } } else { edit(document) { $0.tab() } }
        case (.backspace, []): edit(document) { $0.deleteBackward() }
        case (.backspace, _), (.character("w"), .control): edit(document) { $0.deleteWordBackward() }
        case (.delete, _), (.character("d"), .control): edit(document) { $0.deleteForward() }
        case (.character("u"), .control): edit(document) { $0.deleteToLineStart() }
        case (.character("k"), .control): edit(document) { $0.deleteToLineEnd() }
        case (.character("z"), .control): edit(document) { _ = $0.undo() }
        case (.character("y"), .control), (.character("z"), .alt): edit(document) { _ = $0.redo() }
        case (.left, []), (.character("b"), .control): move(document) { $0.move(.left, selecting: selecting) }
        case (.right, []), (.character("f"), .control): move(document) { $0.move(.right, selecting: selecting) }
        case (.up, []), (.character("p"), .control): move(document) { $0.move(.up, selecting: selecting) }
        case (.down, []), (.character("n"), .control): move(document) { $0.move(.down, selecting: selecting) }
        case (.left, _), (.character("b"), .alt): move(document) { $0.move(.wordLeft, selecting: selecting) }
        case (.right, _), (.character("f"), .alt): move(document) { $0.move(.wordRight, selecting: selecting) }
        case (.home, []), (.character("a"), .control): move(document) { $0.move(.lineStart, selecting: selecting) }
        case (.end, []), (.character("e"), .control): move(document) { $0.move(.lineEnd, selecting: selecting) }
        case (.home, _), (.up, _): move(document) { $0.move(.documentStart, selecting: selecting) }
        case (.end, _), (.down, _): move(document) { $0.move(.documentEnd, selecting: selecting) }
        case (.pageUp, _): move(document) { $0.move(.pageUp(page), selecting: selecting) }
        case (.pageDown, _): move(document) { $0.move(.pageDown(page), selecting: selecting) }
        case (.character("a"), .alt): move(document) { $0.selectAll() }
        case (.character("c"), .control):
            // Copies what is selected. It never quits from here: there may be unsaved work.
            let text = editor(for: document).buffer.selectedText
            if !text.isEmpty {
                copyText(text)
                flash("Copied")
            }
        case (.character("x"), .control):
            let text = editor(for: document).buffer.selectedText
            if !text.isEmpty {
                copyText(text)
                edit(document) { _ = $0.deleteSelection() }
            }
        case (.character("v"), .control):
            if let text = pasteText(), !text.isEmpty { edit(document) { $0.insert(text) } }
        default:
            break
        }
        // While typing, every key belongs to the editor.
        return true
    }

    func editorPaste(_ text: String) -> Bool {
        guard editing, let document = model.currentDocument, document.isEditable else { return false }
        edit(document) { $0.insert(text) }
        return true
    }

    func scriptHints() -> [Hint] {
        guard let document = model.currentDocument, document.isEditable else { return [] }
        var hints = [Hint("⏎", "edit")]
        if document.canSave { hints.append(Hint("Ctrl-S", "save")) }
        if document.canRevert { hints.append(Hint("X", "revert")) }
        return hints
    }
}
