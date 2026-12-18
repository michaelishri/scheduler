import Foundation

/// One line of text being typed: a name, a path, a number.
public struct LineField: Equatable, Sendable {
    public private(set) var text: String
    /// How many characters are before the cursor.
    public private(set) var cursor: Int

    public init(_ text: String = "") {
        self.text = text
        cursor = text.count
    }

    private func index(_ offset: Int) -> String.Index { text.index(text.startIndex, offsetBy: offset) }

    public mutating func insert(_ piece: String) {
        // One line: a paste with line breaks goes in as spaces, and nothing that cannot be seen.
        let clean = String(piece.map { $0.isNewline || $0 == "\t" ? " " : $0 }.filter { character in
            !character.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        })
        guard !clean.isEmpty else { return }
        let before = String(text[..<index(cursor)]) + clean
        text = before + text[index(cursor)...]
        cursor = before.count
    }

    public mutating func backspace() {
        guard cursor > 0 else { return }
        text.remove(at: index(cursor - 1))
        cursor -= 1
    }

    public mutating func delete() {
        guard cursor < text.count else { return }
        text.remove(at: index(cursor))
    }

    public mutating func left() { cursor = max(cursor - 1, 0) }
    public mutating func right() { cursor = min(cursor + 1, text.count) }
    public mutating func home() { cursor = 0 }
    public mutating func end() { cursor = text.count }

    private func wordStart(before offset: Int) -> Int {
        let characters = Array(text)
        var at = offset
        while at > 0, !(characters[at - 1].isLetter || characters[at - 1].isNumber) { at -= 1 }
        while at > 0, characters[at - 1].isLetter || characters[at - 1].isNumber { at -= 1 }
        return at
    }

    private func wordEnd(after offset: Int) -> Int {
        let characters = Array(text)
        var at = offset
        while at < characters.count, !(characters[at].isLetter || characters[at].isNumber) { at += 1 }
        while at < characters.count, characters[at].isLetter || characters[at].isNumber { at += 1 }
        return at
    }

    public mutating func wordLeft() { cursor = wordStart(before: cursor) }
    public mutating func wordRight() { cursor = wordEnd(after: cursor) }

    public mutating func deleteWordBack() {
        let start = wordStart(before: cursor)
        text.removeSubrange(index(start)..<index(cursor))
        cursor = start
    }

    public mutating func deleteToStart() {
        text.removeSubrange(text.startIndex..<index(cursor))
        cursor = 0
    }

    public mutating func deleteToEnd() {
        text.removeSubrange(index(cursor)...)
    }

    /// Puts the cursor at a cell of the field as `window` shows it.
    public mutating func click(cell: Int, width: Int) {
        let shown = window(width: width)
        var at = 0, count = 0
        for character in shown.text {
            let wide = Cells.width(of: character)
            if at + wide > cell { break }
            at += wide
            count += 1
        }
        cursor = min(shown.first + count, text.count)
    }

    /// Acts on a key. False when the key is not one a line of text uses.
    @discardableResult
    public mutating func key(_ press: KeyPress) -> Bool {
        if let character = press.typed {
            insert(String(character))
            return true
        }
        switch (press.key, press.modifiers) {
        case (.backspace, []): backspace()
        case (.backspace, _), (.character("w"), .control): deleteWordBack()
        case (.delete, _), (.character("d"), .control): delete()
        case (.left, []), (.character("b"), .control): left()
        case (.right, []), (.character("f"), .control): right()
        case (.left, _), (.character("b"), .alt): wordLeft()
        case (.right, _), (.character("f"), .alt): wordRight()
        case (.home, _), (.character("a"), .control): home()
        case (.end, _), (.character("e"), .control): end()
        case (.character("u"), .control): deleteToStart()
        case (.character("k"), .control): deleteToEnd()
        default: return false
        }
        return true
    }

    /// The part of the text that shows in `width` cells with the cursor in view, the character it
    /// starts at, and the cell the cursor is on.
    public func window(width: Int) -> (text: String, first: Int, cursorCell: Int) {
        guard width > 0 else { return ("", 0, 0) }
        let characters = Array(text)
        // As far left as keeps the cursor inside, with one cell spare for the cursor at the end.
        var first = 0
        var used = characters[..<cursor].reduce(0) { $0 + Cells.width(of: $1) }
        while used > width - 1, first < cursor {
            used -= Cells.width(of: characters[first])
            first += 1
        }
        var shown = "", cells = 0
        for character in characters[first...] {
            let wide = Cells.width(of: character)
            if cells + wide > width { break }
            shown.append(character)
            cells += wide
        }
        return (shown, first, used)
    }
}
