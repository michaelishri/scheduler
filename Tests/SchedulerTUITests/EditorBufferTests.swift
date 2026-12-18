import Foundation
import Testing
@testable import SchedulerTUI

@Suite struct EditorBufferTests {
    typealias Position = EditorBuffer.Position

    private func at(_ line: Int, _ column: Int) -> Position { Position(line: line, column: column) }

    @Test func textGoesInAndComesOutUnchanged() {
        for text in ["", "one", "one\n", "one\ntwo", "#!/bin/sh\necho hi\n\n", "a\r\nb\r\n", "tab\there\n", "日本語\ncafé ✓\n"] {
            #expect(EditorBuffer(text).text == text)
        }
        let buffer = EditorBuffer("#!/bin/sh\necho hi\n")
        #expect(buffer.lines == ["#!/bin/sh", "echo hi", ""])
        #expect(buffer.cursor == at(0, 0) && buffer.selection == nil)
        // A file with Windows line endings keeps them, new lines included.
        var windows = EditorBuffer("a\r\nb")
        windows.move(.documentEnd)
        windows.newline()
        windows.insert("c")
        #expect(windows.text == "a\r\nb\r\nc")
    }

    @Test func typingAndDeleting() {
        var buffer = EditorBuffer("echo\n")
        buffer.move(.lineEnd)
        for character in " hi" { buffer.insert(String(character)) }
        #expect(buffer.text == "echo hi\n" && buffer.cursor == at(0, 7))
        buffer.deleteBackward()
        #expect(buffer.text == "echo h\n")
        buffer.move(.lineStart)
        buffer.deleteForward()
        #expect(buffer.text == "cho h\n" && buffer.cursor == at(0, 0))
        // Nothing before the start, nothing after the end.
        buffer.deleteBackward()
        #expect(buffer.text == "cho h\n")
        buffer.move(.documentEnd)
        buffer.deleteForward()
        #expect(buffer.text == "cho h\n")
        // Deleting at the start of a line joins it to the one before.
        buffer.deleteBackward()
        #expect(buffer.text == "cho h" && buffer.cursor == at(0, 5))
        buffer.move(.lineStart)
        buffer.insert("e")
        #expect(buffer.text == "echo h")
        // An accented letter typed as two code points is one character to delete.
        buffer.move(.lineEnd)
        buffer.insert("e\u{301}")
        buffer.deleteBackward()
        #expect(buffer.text == "echo h")
    }

    @Test func aPasteOfSeveralLines() {
        var buffer = EditorBuffer("start end")
        buffer.moveTo(at(0, 6))
        buffer.insert("one\r\ntwo\n\tthree ")
        #expect(buffer.lines == ["start one", "two", "\tthree end"])
        #expect(buffer.cursor == at(2, 7))
        do { let done = buffer.undo(); #expect(done) }
        #expect(buffer.text == "start end" && buffer.cursor == at(0, 6))
    }

    @Test func aNewLineKeepsTheIndentation() {
        var buffer = EditorBuffer("if true; then\n    echo one")
        buffer.move(.documentEnd)
        buffer.newline()
        buffer.insert("x")
        #expect(buffer.lines == ["if true; then", "    echo one", "    x"])
        // Only the indentation before the cursor counts.
        buffer.moveTo(at(1, 2))
        buffer.newline()
        #expect(buffer.lines == ["if true; then", "  ", "    echo one", "    x"])
        #expect(buffer.cursor == at(2, 2))
        var tabs = EditorBuffer("\tdeep")
        tabs.move(.documentEnd)
        tabs.newline()
        #expect(tabs.text == "\tdeep\n\t")
    }

    @Test func tabMakesSpacesToTheNextStop() {
        var buffer = EditorBuffer("ab")
        buffer.tabWidth = 4
        buffer.move(.lineEnd)
        buffer.tab()
        #expect(buffer.text == "ab  " && buffer.cursor == at(0, 4))
        buffer.tab()
        #expect(buffer.text == "ab      ")
        buffer.tabWidth = 2
        buffer.insert("x")
        buffer.tab()
        #expect(buffer.text == "ab      x ")
        // After a real tab in the file, the stop is where the tab left the pen.
        var mixed = EditorBuffer("\tx")
        mixed.tabWidth = 4
        mixed.move(.lineEnd)
        mixed.tab()
        #expect(mixed.text == "\tx   ")
    }

    @Test func selectedLinesAreIndentedAndOutdented() {
        var buffer = EditorBuffer("one\ntwo\n\nthree\nfour")
        buffer.moveTo(at(0, 1))
        buffer.moveTo(at(3, 2), selecting: true)
        buffer.tab()
        // Empty lines are left empty.
        #expect(buffer.lines == ["    one", "    two", "", "    three", "four"])
        #expect(buffer.selection == at(0, 5)..<at(3, 6))
        buffer.backTab()
        #expect(buffer.lines == ["one", "two", "", "three", "four"])
        #expect(buffer.selection == at(0, 1)..<at(3, 2))
        // A selection that stops at the start of a line leaves that line alone.
        buffer.moveTo(at(0, 0))
        buffer.moveTo(at(2, 0), selecting: true)
        buffer.tab()
        #expect(buffer.lines == ["    one", "    two", "", "three", "four"])
        // Without a selection, Shift-Tab outdents the line the cursor is on, by what there is.
        var single = EditorBuffer("  x\n\ty\nz")
        single.moveTo(at(0, 3))
        single.backTab()
        #expect(single.lines[0] == "x" && single.cursor == at(0, 1))
        single.moveTo(at(1, 2))
        single.backTab()
        #expect(single.lines[1] == "y")
        let before = single
        single.moveTo(at(2, 1))
        single.backTab()
        #expect(single.text == before.text && !single.canRedo)
    }

    @Test func movingAround() {
        var buffer = EditorBuffer("  first line\n\nlast")
        buffer.move(.right)
        #expect(buffer.cursor == at(0, 1))
        buffer.move(.left)
        buffer.move(.left)
        #expect(buffer.cursor == at(0, 0))
        // Home goes to the text first, then to the very start, and back.
        buffer.moveTo(at(0, 8))
        buffer.move(.lineStart)
        #expect(buffer.cursor == at(0, 2))
        buffer.move(.lineStart)
        #expect(buffer.cursor == at(0, 0))
        buffer.move(.lineStart)
        #expect(buffer.cursor == at(0, 2))
        buffer.move(.lineEnd)
        #expect(buffer.cursor == at(0, 12))
        // Right at the end of a line goes to the next; left at the start goes back.
        buffer.move(.right)
        #expect(buffer.cursor == at(1, 0))
        buffer.move(.left)
        #expect(buffer.cursor == at(0, 12))
        buffer.move(.documentEnd)
        #expect(buffer.cursor == at(2, 4))
        buffer.move(.right)
        #expect(buffer.cursor == at(2, 4))
        buffer.move(.documentStart)
        #expect(buffer.cursor == at(0, 0))
        buffer.moveTo(at(99, 99))
        #expect(buffer.cursor == at(2, 4))
        buffer.moveTo(at(-1, -1))
        #expect(buffer.cursor == at(0, 0))
    }

    @Test func upAndDownRememberTheColumn() {
        var buffer = EditorBuffer("a long first line\nab\n\nanother long line")
        buffer.moveTo(at(0, 10))
        buffer.move(.down)
        #expect(buffer.cursor == at(1, 2))
        buffer.move(.down)
        #expect(buffer.cursor == at(2, 0))
        buffer.move(.down)
        #expect(buffer.cursor == at(3, 10))
        // Past the last line: to its end. Before the first: to its start.
        buffer.move(.down)
        #expect(buffer.cursor == at(3, 17))
        buffer.moveTo(at(1, 1))
        buffer.move(.up)
        buffer.move(.up)
        #expect(buffer.cursor == at(0, 0))
        // Moving sideways forgets the remembered column.
        buffer.moveTo(at(0, 10))
        buffer.move(.down)
        buffer.move(.left)
        buffer.move(.up)
        #expect(buffer.cursor == at(0, 1))
        buffer.moveTo(at(0, 3))
        buffer.move(.pageDown(2))
        #expect(buffer.cursor == at(2, 0))
        buffer.move(.pageDown(10))
        #expect(buffer.cursor == at(3, 17))
        buffer.move(.pageUp(2))
        #expect(buffer.cursor.line == 1)
    }

    @Test func upAndDownGoByCellsNotCharacters() {
        // The wide characters and the tab take two and four cells.
        var buffer = EditorBuffer("abcdefgh\n日本語\n\tx\nabcdefgh")
        buffer.tabWidth = 4
        buffer.moveTo(at(0, 4))
        buffer.move(.down)
        #expect(buffer.cursor == at(1, 2))
        buffer.move(.down)
        #expect(buffer.cursor == at(2, 1))
        buffer.move(.down)
        #expect(buffer.cursor == at(3, 4))
        #expect(buffer.cell(of: at(1, 2)) == 4 && buffer.cell(of: at(2, 1)) == 4 && buffer.cell(of: at(2, 2)) == 5)
        // A click in the left half of a wide character goes before it, in the right half after it.
        #expect(buffer.column(line: 1, row: 0, cell: 2) == 1)
        #expect(buffer.column(line: 1, row: 0, cell: 3) == 2)
        #expect(buffer.column(line: 2, row: 0, cell: 1) == 0)
        #expect(buffer.column(line: 2, row: 0, cell: 3) == 1)
        #expect(buffer.column(line: 0, row: 0, cell: 99) == 8)
    }

    @Test func wrappedLinesAreMovedThroughRowByRow() {
        var buffer = EditorBuffer("0123456789abcdefghijKLMNO\nshort")
        buffer.wrapWidth = 10
        #expect(buffer.rowStarts(of: 0) == [0, 10, 20])
        #expect(buffer.row(of: at(0, 9)) == 0 && buffer.row(of: at(0, 10)) == 1 && buffer.row(of: at(0, 25)) == 2)
        #expect(buffer.cell(of: at(0, 13)) == 3)
        buffer.moveTo(at(0, 3))
        buffer.move(.down)
        #expect(buffer.cursor == at(0, 13))
        buffer.move(.down)
        #expect(buffer.cursor == at(0, 23))
        buffer.move(.down)
        #expect(buffer.cursor == at(1, 3))
        buffer.move(.up)
        buffer.move(.up)
        buffer.move(.up)
        #expect(buffer.cursor == at(0, 3))
        // From the end of the short line, Up lands on the last row above, at the same cell.
        buffer.moveTo(at(1, 5))
        buffer.move(.up)
        #expect(buffer.cursor == at(0, 25))
        buffer.move(.up)
        #expect(buffer.cursor == at(0, 15))
        // A cell past the end of a full row stays on that row, and does not slip to the start of the next.
        #expect(buffer.column(line: 0, row: 0, cell: 99) == 9)
        #expect(buffer.column(line: 0, row: 2, cell: 99) == 25)
        #expect(buffer.column(line: 0, row: 1, cell: 0) == 10)
        // Not wrapped: one row however long.
        buffer.wrapWidth = nil
        #expect(buffer.rowStarts(of: 0) == [0] && buffer.cell(of: at(0, 13)) == 13)
    }

    @Test func wordsAreSteppedOverAndDeleted() {
        var buffer = EditorBuffer("echo \"$HOME/bin\"  next_word\nsecond")
        buffer.move(.wordRight)
        #expect(buffer.cursor == at(0, 4))
        buffer.move(.wordRight)
        #expect(buffer.cursor == at(0, 7))
        buffer.move(.wordRight)
        #expect(buffer.cursor == at(0, 11))
        buffer.move(.lineEnd)
        buffer.move(.wordLeft)
        #expect(buffer.cursor == at(0, 18))
        buffer.move(.wordLeft)
        #expect(buffer.cursor == at(0, 15))
        // At the end of a line a word step goes to the next line, and back.
        buffer.move(.lineEnd)
        buffer.move(.wordRight)
        #expect(buffer.cursor == at(1, 0))
        buffer.move(.wordLeft)
        #expect(buffer.cursor == at(0, 27))
        buffer.deleteWordBackward()
        #expect(buffer.lines[0] == "echo \"$HOME/bin\"  ")
        buffer.deleteWordBackward()
        #expect(buffer.lines[0] == "echo \"$HOME/bin")
        buffer.moveTo(at(0, 4))
        buffer.deleteToLineEnd()
        #expect(buffer.lines == ["echo", "second"])
        // At the end of the line, it takes the line break.
        buffer.deleteToLineEnd()
        #expect(buffer.lines == ["echosecond"])
        buffer.deleteToLineStart()
        #expect(buffer.lines == ["second"] && buffer.cursor == at(0, 0))
        buffer.selectWord(at: at(0, 2))
        #expect(buffer.selectedText == "second")
        var words = EditorBuffer("run --flag=value")
        words.selectWord(at: at(0, 5))
        #expect(words.selectedText == "--")
        words.selectWord(at: at(0, 99))
        #expect(words.selectedText == "value")
    }

    @Test func selecting() {
        var buffer = EditorBuffer("one two\nthree\nfour")
        buffer.moveTo(at(0, 4))
        buffer.move(.right, selecting: true)
        buffer.move(.right, selecting: true)
        #expect(buffer.selectedText == "tw" && buffer.selection == at(0, 4)..<at(0, 6))
        buffer.move(.down, selecting: true)
        #expect(buffer.selectedText == "two\nthree")
        // Backwards past where it began: the selection turns round.
        buffer.move(.documentStart, selecting: true)
        #expect(buffer.selectedText == "one " && buffer.cursor == at(0, 0) && buffer.anchor == at(0, 4))
        // Moving without Shift lets go of it, at the edge on that side.
        buffer.move(.right)
        #expect(buffer.selection == nil && buffer.cursor == at(0, 4))
        buffer.move(.wordRight, selecting: true)
        buffer.move(.left)
        #expect(buffer.selection == nil && buffer.cursor == at(0, 4))
        // Back to where it began is no selection at all.
        buffer.move(.right, selecting: true)
        buffer.move(.left, selecting: true)
        #expect(buffer.selection == nil && buffer.selectedText.isEmpty)

        buffer.selectAll()
        #expect(buffer.selectedText == "one two\nthree\nfour")
        // Typing replaces what is selected; so does a paste, and Delete just removes it.
        buffer.insert("x")
        #expect(buffer.text == "x" && buffer.cursor == at(0, 1))
        do { let done = buffer.undo(); #expect(done) }
        #expect(buffer.text == "one two\nthree\nfour")
        buffer.moveTo(at(0, 3))
        buffer.moveTo(at(2, 0), selecting: true)
        buffer.deleteBackward()
        #expect(buffer.text == "onefour" && buffer.cursor == at(0, 3))
        buffer.moveTo(at(0, 0))
        buffer.moveTo(at(0, 3), selecting: true)
        buffer.deleteForward()
        #expect(buffer.text == "four")
        buffer.selectAll()
        buffer.clearSelection()
        #expect(buffer.selection == nil)
        do { let deleted = buffer.deleteSelection(); #expect(!deleted) }
    }

    @Test func undoAndRedo() {
        var buffer = EditorBuffer("start")
        do {
            let undone = buffer.undo(), redone = buffer.redo()
            #expect(!buffer.canUndo && !undone && !redone)
        }
        buffer.move(.lineEnd)
        for character in " typed" { buffer.insert(String(character)) }
        buffer.newline()
        for character in "more" { buffer.insert(String(character)) }
        #expect(buffer.text == "start typed\nmore")
        // A run of typing is one step; so is the new line.
        do { let done = buffer.undo(); #expect(done) }
        #expect(buffer.text == "start typed\n")
        do { let done = buffer.undo(); #expect(done) }
        #expect(buffer.text == "start typed" && buffer.cursor == at(0, 11))
        do { let done = buffer.undo(); #expect(done) }
        #expect(buffer.text == "start" && buffer.cursor == at(0, 5))
        #expect(!buffer.canUndo)
        do {
            let first = buffer.redo(), second = buffer.redo()
            #expect(first && second)
        }
        #expect(buffer.text == "start typed\n" && buffer.cursor == at(1, 0))
        // A new change after an undo: what was undone can no longer be redone.
        buffer.insert("x")
        #expect(!buffer.canRedo)
        #expect(buffer.text == "start typed\nx")

        // Moving between two bursts of typing makes them two steps.
        var bursts = EditorBuffer("")
        bursts.insert("a")
        bursts.insert("b")
        bursts.move(.left)
        bursts.insert("c")
        #expect(bursts.text == "acb")
        bursts.undo()
        #expect(bursts.text == "ab")
        bursts.undo()
        #expect(bursts.text == "")
        // So does a run of deletes after typing.
        var deletes = EditorBuffer("")
        for character in "abcd" { deletes.insert(String(character)) }
        deletes.deleteBackward()
        deletes.deleteBackward()
        deletes.undo()
        #expect(deletes.text == "abcd")
        deletes.undo()
        #expect(deletes.text == "")
    }

    @Test func readingTheFileAgainKeepsThePlace() {
        var buffer = EditorBuffer("one\ntwo\nthree")
        buffer.moveTo(at(2, 4))
        buffer.insert("!")
        buffer.load("one\ntwo")
        #expect(buffer.text == "one\ntwo")
        #expect(buffer.cursor == at(1, 3))
        #expect(!buffer.canUndo && buffer.selection == nil)
        buffer.load("")
        #expect(buffer.lines == [""] && buffer.cursor == at(0, 0))
    }

    /// Whatever is done to it, the buffer stays in one piece: a cursor inside the text, and text that
    /// reads back as what the same steps make of a plain string.
    @Test func randomEditingKeepsItInOnePiece() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<60 {
            var buffer = EditorBuffer("#!/bin/sh\n\techo \"日本語\"\n\nexit 0\n")
            buffer.wrapWidth = Bool.random(using: &generator) ? 7 : nil
            for _ in 0..<200 {
                let selecting = Int.random(in: 0..<4, using: &generator) == 0
                switch Int.random(in: 0..<22, using: &generator) {
                case 0: buffer.insert("x")
                case 1: buffer.insert("語")
                case 2: buffer.insert("two\nlines")
                case 3: buffer.newline()
                case 4: buffer.tab()
                case 5: buffer.backTab()
                case 6: buffer.deleteBackward()
                case 7: buffer.deleteForward()
                case 8: buffer.deleteWordBackward()
                case 9: buffer.deleteToLineEnd()
                case 10: buffer.deleteToLineStart()
                case 11: buffer.undo()
                case 12: buffer.redo()
                case 13: buffer.move(.left, selecting: selecting)
                case 14: buffer.move(.right, selecting: selecting)
                case 15: buffer.move(.up, selecting: selecting)
                case 16: buffer.move(.down, selecting: selecting)
                case 17: buffer.move(.wordLeft, selecting: selecting)
                case 18: buffer.move(.wordRight, selecting: selecting)
                case 19: buffer.move(Bool.random(using: &generator) ? .lineStart : .lineEnd, selecting: selecting)
                case 20: buffer.move(Bool.random(using: &generator) ? .pageUp(3) : .pageDown(3), selecting: selecting)
                default: buffer.selectAll()
                }
                #expect(!buffer.lines.isEmpty)
                #expect(buffer.lines.indices.contains(buffer.cursor.line))
                #expect((0...buffer.lines[buffer.cursor.line].count).contains(buffer.cursor.column))
                if let anchor = buffer.anchor {
                    #expect(buffer.lines.indices.contains(anchor.line) && anchor.column <= buffer.lines[anchor.line].count)
                }
                #expect(!buffer.lines.contains { $0.contains("\n") })
                _ = buffer.cell(of: buffer.cursor)
                _ = buffer.selectedText
            }
            #expect(EditorBuffer(buffer.text).lines == buffer.lines)
            // Everything can be undone, back to what was read.
            while buffer.undo() {}
            #expect(buffer.text == "#!/bin/sh\n\techo \"日本語\"\n\nexit 0\n")
        }
    }
}
