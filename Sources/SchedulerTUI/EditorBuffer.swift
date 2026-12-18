import Foundation

/// The text of a script while it is being edited: the lines, where the cursor is, what is
/// selected, and what can be undone. It knows nothing about the screen except how wide a row is,
/// which decides where Up and Down go when long lines are wrapped.
public struct EditorBuffer: Sendable {
    /// A place between two characters: `column` characters into `line`.
    public struct Position: Equatable, Comparable, Hashable, Sendable {
        public var line: Int
        public var column: Int

        public init(line: Int = 0, column: Int = 0) {
            self.line = line
            self.column = column
        }

        public static func < (a: Position, b: Position) -> Bool {
            a.line < b.line || (a.line == b.line && a.column < b.column)
        }
    }

    public enum Move: Equatable, Sendable {
        case left, right, up, down
        case wordLeft, wordRight
        /// Home goes to the first character that is not indentation, and from there to the line's very start.
        case lineStart, lineEnd
        case documentStart, documentEnd
        case pageUp(Int), pageDown(Int)
    }

    /// The lines, without their line endings. There is always at least one.
    public private(set) var lines: [String] = [""]
    public private(set) var cursor = Position()
    /// Where the selection began. The selection runs from here to the cursor.
    public private(set) var anchor: Position?
    /// The line ending the text came with, and is put back with.
    public private(set) var lineEnding = "\n"
    public var tabWidth = 4
    /// The width rows are wrapped to, or nil when long lines are not wrapped.
    public var wrapWidth: Int?

    /// The cell the cursor is trying to stay in while it moves up and down.
    private var wantedCell: Int?
    private struct Snapshot: Sendable {
        var lines: [String]
        var cursor: Position
        var anchor: Position?
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    /// What the last change was, so that a run of typing is undone in one step.
    private var lastEdit: Edit?
    private enum Edit { case typing, deleting, other }
    private static let undoLimit = 500

    public init(_ text: String = "") {
        setText(text)
    }

    // MARK: Text

    public var text: String { lines.joined(separator: lineEnding) }

    /// Replaces everything, as when the file is read again. The cursor stays as near as it can, and
    /// there is nothing to undo afterwards.
    public mutating func load(_ text: String) {
        setText(text)
        cursor = clamped(cursor)
        anchor = nil
        wantedCell = nil
        undoStack = []
        redoStack = []
        lastEdit = nil
    }

    private mutating func setText(_ text: String) {
        lineEnding = text.contains("\r\n") ? "\r\n" : "\n"
        lines = Self.split(text)
    }

    private static func split(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        for character in text {
            // "\r\n" is one character to Swift.
            if character == "\n" || character == "\r\n" || character == "\r" {
                lines.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        lines.append(current)
        return lines
    }

    private func clamped(_ position: Position) -> Position {
        let line = min(max(position.line, 0), lines.count - 1)
        return Position(line: line, column: min(max(position.column, 0), lines[line].count))
    }

    private func index(_ position: Position) -> String.Index {
        lines[position.line].index(lines[position.line].startIndex, offsetBy: position.column)
    }

    // MARK: Selection

    /// What is selected, from its start to its end, or nil when nothing is.
    public var selection: Range<Position>? {
        guard let anchor, anchor != cursor else { return nil }
        return min(anchor, cursor)..<max(anchor, cursor)
    }

    public var selectedText: String {
        guard let selection else { return "" }
        return text(in: selection)
    }

    private func text(in range: Range<Position>) -> String {
        if range.lowerBound.line == range.upperBound.line {
            return String(lines[range.lowerBound.line][index(range.lowerBound)..<index(range.upperBound)])
        }
        var parts = [String(lines[range.lowerBound.line][index(range.lowerBound)...])]
        parts += lines[(range.lowerBound.line + 1)..<range.upperBound.line]
        parts.append(String(lines[range.upperBound.line][..<index(range.upperBound)]))
        return parts.joined(separator: "\n")
    }

    public mutating func selectAll() {
        anchor = Position()
        cursor = Position(line: lines.count - 1, column: lines[lines.count - 1].count)
        wantedCell = nil
        lastEdit = nil
    }

    public mutating func clearSelection() {
        anchor = nil
    }

    /// Selects the word at a position, as a double click does.
    public mutating func selectWord(at position: Position) {
        let position = clamped(position)
        let line = Array(lines[position.line])
        guard !line.isEmpty else {
            moveTo(position)
            return
        }
        let at = min(position.column, line.count - 1)
        let kind = Self.kind(line[at])
        var start = at, end = at + 1
        while start > 0, Self.kind(line[start - 1]) == kind { start -= 1 }
        while end < line.count, Self.kind(line[end]) == kind { end += 1 }
        anchor = Position(line: position.line, column: start)
        cursor = Position(line: position.line, column: end)
        wantedCell = nil
        lastEdit = nil
    }

    // MARK: Editing

    private mutating func checkpoint(_ edit: Edit) {
        // More of the same kind of change joins the step before it.
        if edit != .other, edit == lastEdit, !undoStack.isEmpty {
            redoStack = []
            return
        }
        undoStack.append(Snapshot(lines: lines, cursor: cursor, anchor: anchor))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack = []
        lastEdit = edit
    }

    private mutating func remove(_ range: Range<Position>) {
        let head = lines[range.lowerBound.line][..<index(range.lowerBound)]
        let tail = lines[range.upperBound.line][index(range.upperBound)...]
        lines.replaceSubrange(range.lowerBound.line...range.upperBound.line, with: [String(head + tail)])
        cursor = range.lowerBound
        anchor = nil
    }

    private mutating func put(_ text: String) {
        let pieces = Self.split(text)
        let line = lines[cursor.line]
        let at = index(cursor)
        let head = String(line[..<at]), tail = String(line[at...])
        if pieces.count == 1 {
            // Counted after joining: a piece may complete the character before it (an accent, part of an emoji).
            let before = head + pieces[0]
            lines[cursor.line] = before + tail
            cursor.column = before.count
        } else {
            var new = pieces
            new[0] = head + new[0]
            let lastColumn = new[new.count - 1].count
            new[new.count - 1] += tail
            lines.replaceSubrange(cursor.line...cursor.line, with: new)
            cursor = Position(line: cursor.line + pieces.count - 1, column: lastColumn)
        }
    }

    /// Puts text at the cursor, in place of what is selected. The text may hold several lines, as a paste does.
    public mutating func insert(_ text: String) {
        guard !text.isEmpty else { return }
        let single = text.count == 1 && text != "\n" && text != "\r\n" && text != "\r"
        checkpoint(single && selection == nil ? .typing : .other)
        if let selection { remove(selection) }
        put(text)
        wantedCell = nil
        if !single { lastEdit = nil }
    }

    /// Starts a new line with the indentation of the one the cursor is on.
    public mutating func newline() {
        checkpoint(.other)
        if let selection { remove(selection) }
        let before = lines[cursor.line].prefix(cursor.column)
        put("\n" + before.prefix { $0 == " " || $0 == "\t" })
        wantedCell = nil
        lastEdit = nil
    }

    /// Tab: spaces up to the next tab stop. With lines selected, indents them.
    public mutating func tab() {
        if let selection, selection.lowerBound.line != selection.upperBound.line {
            indent(selection, by: 1)
            return
        }
        checkpoint(.other)
        if let selection { remove(selection) }
        let width = max(tabWidth, 1)
        put(String(repeating: " ", count: width - cell(of: cursor) % width))
        wantedCell = nil
        lastEdit = nil
    }

    /// Shift-Tab: takes one step of indentation off the line, or off every selected line.
    public mutating func backTab() {
        indent(selection ?? cursor..<cursor, by: -1)
    }

    private mutating func indent(_ range: Range<Position>, by direction: Int) {
        // A selection that ends at the start of a line does not include that line.
        let last = range.upperBound.column == 0 && range.upperBound.line > range.lowerBound.line ? range.upperBound.line - 1 : range.upperBound.line
        let width = max(tabWidth, 1)
        var changes: [Int: Int] = [:]
        var new = lines
        for line in range.lowerBound.line...last {
            if direction > 0 {
                guard !lines[line].isEmpty else { continue }
                new[line] = String(repeating: " ", count: width) + lines[line]
                changes[line] = width
            } else {
                var removed = 0
                var rest = Substring(lines[line])
                if rest.first == "\t" {
                    rest = rest.dropFirst()
                    removed = 1
                } else {
                    while removed < width, rest.first == " " {
                        rest = rest.dropFirst()
                        removed += 1
                    }
                }
                guard removed > 0 else { continue }
                new[line] = String(rest)
                changes[line] = -removed
            }
        }
        guard !changes.isEmpty else { return }
        checkpoint(.other)
        lines = new
        func shifted(_ position: Position) -> Position {
            Position(line: position.line, column: max(0, position.column + (changes[position.line] ?? 0)))
        }
        cursor = shifted(cursor)
        anchor = anchor.map(shifted)
        wantedCell = nil
        lastEdit = nil
    }

    /// Deletes what is selected. False when nothing was.
    @discardableResult
    public mutating func deleteSelection() -> Bool {
        guard let selection else { return false }
        checkpoint(.other)
        remove(selection)
        wantedCell = nil
        lastEdit = nil
        return true
    }

    private mutating func delete(to target: Position, _ edit: Edit) {
        guard target != cursor else { return }
        checkpoint(edit)
        remove(min(target, cursor)..<max(target, cursor))
        wantedCell = nil
    }

    public mutating func deleteBackward() {
        if deleteSelection() { return }
        delete(to: stepped(cursor, by: -1), .deleting)
    }

    public mutating func deleteForward() {
        if deleteSelection() { return }
        delete(to: stepped(cursor, by: 1), .deleting)
    }

    public mutating func deleteWordBackward() {
        if deleteSelection() { return }
        delete(to: word(from: cursor, forward: false), .other)
        lastEdit = nil
    }

    public mutating func deleteToLineStart() {
        if deleteSelection() { return }
        delete(to: Position(line: cursor.line, column: 0), .other)
        lastEdit = nil
    }

    public mutating func deleteToLineEnd() {
        if deleteSelection() { return }
        // At the end of a line, the line break goes: the next line joins this one.
        let end = Position(line: cursor.line, column: lines[cursor.line].count)
        delete(to: cursor == end ? stepped(cursor, by: 1) : end, .other)
        lastEdit = nil
    }

    // MARK: Undo

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let snapshot = undoStack.popLast() else { return false }
        redoStack.append(Snapshot(lines: lines, cursor: cursor, anchor: anchor))
        restore(snapshot)
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let snapshot = redoStack.popLast() else { return false }
        undoStack.append(Snapshot(lines: lines, cursor: cursor, anchor: anchor))
        restore(snapshot)
        return true
    }

    private mutating func restore(_ snapshot: Snapshot) {
        lines = snapshot.lines
        cursor = snapshot.cursor
        anchor = snapshot.anchor
        wantedCell = nil
        lastEdit = nil
    }

    // MARK: Moving

    /// One character on or back, across line breaks.
    private func stepped(_ position: Position, by direction: Int) -> Position {
        if direction < 0 {
            if position.column > 0 { return Position(line: position.line, column: position.column - 1) }
            guard position.line > 0 else { return position }
            return Position(line: position.line - 1, column: lines[position.line - 1].count)
        }
        if position.column < lines[position.line].count { return Position(line: position.line, column: position.column + 1) }
        guard position.line + 1 < lines.count else { return position }
        return Position(line: position.line + 1, column: 0)
    }

    private enum Kind { case word, space, other }

    private static func kind(_ character: Character) -> Kind {
        if character.isLetter || character.isNumber || character == "_" { return .word }
        return character.isWhitespace ? .space : .other
    }

    /// The start of the word before, or the end of the word after.
    private func word(from position: Position, forward: Bool) -> Position {
        var position = position
        let line = Array(lines[position.line])
        if forward {
            guard position.column < line.count else { return stepped(position, by: 1) }
            while position.column < line.count, Self.kind(line[position.column]) == .space { position.column += 1 }
            guard position.column < line.count else { return position }
            let kind = Self.kind(line[position.column])
            while position.column < line.count, Self.kind(line[position.column]) == kind { position.column += 1 }
        } else {
            guard position.column > 0 else { return stepped(position, by: -1) }
            while position.column > 0, Self.kind(line[position.column - 1]) == .space { position.column -= 1 }
            guard position.column > 0 else { return position }
            let kind = Self.kind(line[position.column - 1])
            while position.column > 0, Self.kind(line[position.column - 1]) == kind { position.column -= 1 }
        }
        return position
    }

    /// Where the rows of a line start, as columns. One row when lines are not wrapped.
    public func rowStarts(of line: Int) -> [Int] {
        guard let wrapWidth, wrapWidth > 0 else { return [0] }
        return Cells.rowStarts(lines[line], width: wrapWidth, tab: tabWidth)
    }

    /// The row of its line a position is on.
    public func row(of position: Position) -> Int {
        let starts = rowStarts(of: position.line)
        return (starts.lastIndex { $0 <= position.column }) ?? 0
    }

    /// The cell a position is at, counted from the start of its row.
    public func cell(of position: Position) -> Int {
        let start = rowStarts(of: position.line)[row(of: position)]
        let line = lines[position.line]
        let from = line.index(line.startIndex, offsetBy: start)
        return Cells.width(of: line[from..<index(position)], tab: tabWidth)
    }

    /// The column in a row of a line that is nearest to a cell, as a click or a move up or down wants.
    public func column(line: Int, row: Int, cell: Int) -> Int {
        let starts = rowStarts(of: line)
        let row = min(max(row, 0), starts.count - 1)
        let text = lines[line]
        let end = row + 1 < starts.count ? starts[row + 1] : text.count
        var column = starts[row], at = 0
        var index = text.index(text.startIndex, offsetBy: column)
        while column < end {
            let step = Cells.advance(text[index], at: at, tab: tabWidth)
            // Nearer the next character's left edge than this one's: go past it.
            if at + (step + 1) / 2 > cell { break }
            at += step
            column += 1
            index = text.index(after: index)
        }
        // The last column of a wrapped row belongs to the next row; stay on this one.
        if row + 1 < starts.count, column == end, column > starts[row] { column -= 1 }
        return column
    }

    private func vertical(_ position: Position, rows: Int) -> Position {
        var line = position.line, row = self.row(of: position)
        let cell = wantedCell ?? self.cell(of: position)
        var left = rows
        while left < 0 {
            if row > 0 {
                row -= 1
            } else if line > 0 {
                line -= 1
                row = rowStarts(of: line).count - 1
            } else {
                return Position()
            }
            left += 1
        }
        while left > 0 {
            if row + 1 < rowStarts(of: line).count {
                row += 1
            } else if line + 1 < lines.count {
                line += 1
                row = 0
            } else {
                return Position(line: line, column: lines[line].count)
            }
            left -= 1
        }
        return Position(line: line, column: column(line: line, row: row, cell: cell))
    }

    public mutating func move(_ move: Move, selecting: Bool = false) {
        var target = cursor
        var keepsCell = false
        switch move {
        case .left:
            // Without Shift, leaving a selection puts the cursor at its edge.
            if !selecting, let selection { target = selection.lowerBound } else { target = stepped(cursor, by: -1) }
        case .right:
            if !selecting, let selection { target = selection.upperBound } else { target = stepped(cursor, by: 1) }
        case .wordLeft:
            target = word(from: cursor, forward: false)
        case .wordRight:
            target = word(from: cursor, forward: true)
        case .lineStart:
            let indent = lines[cursor.line].prefix { $0 == " " || $0 == "\t" }.count
            target.column = cursor.column == indent ? 0 : indent
        case .lineEnd:
            target.column = lines[cursor.line].count
        case .documentStart:
            target = Position()
        case .documentEnd:
            target = Position(line: lines.count - 1, column: lines[lines.count - 1].count)
        case .up, .down, .pageUp, .pageDown:
            let rows: Int = switch move {
            case .up: -1
            case .down: 1
            case .pageUp(let count): -max(count, 1)
            case .pageDown(let count): max(count, 1)
            default: 0
            }
            if wantedCell == nil { wantedCell = cell(of: cursor) }
            target = vertical(cursor, rows: rows)
            keepsCell = true
        }
        place(target, selecting: selecting)
        if !keepsCell { wantedCell = nil }
    }

    /// Puts the cursor somewhere, as a click does. With `selecting`, the selection is stretched to there.
    public mutating func moveTo(_ position: Position, selecting: Bool = false) {
        place(clamped(position), selecting: selecting)
        wantedCell = nil
    }

    private mutating func place(_ target: Position, selecting: Bool) {
        if selecting {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        cursor = target
        if anchor == cursor { anchor = nil }
        lastEdit = nil
    }
}
