import Foundation
import Testing
@testable import SchedulerTUI

@Suite struct CellsTests {
    @Test func charactersAreMeasuredInCells() {
        #expect(Cells.width(of: "a" as Character) == 1)
        #expect(Cells.width(of: "é" as Character) == 1)
        // An e and a separate accent are one character, one cell.
        #expect(Cells.width(of: "e\u{301}" as Character) == 1)
        #expect(Cells.width(of: "日" as Character) == 2)
        #expect(Cells.width(of: "😀" as Character) == 2)
        #expect(Cells.width(of: "👨‍👩‍👧" as Character) == 2)
        #expect(Cells.width(of: "🇦🇺" as Character) == 2)
        #expect(Cells.width(of: "✓" as Character) == 1)
        // The same heart, asked for as an emoji.
        #expect(Cells.width(of: "\u{2764}" as Character) == 1)
        #expect(Cells.width(of: "\u{2764}\u{FE0F}" as Character) == 2)
        #expect(Cells.width(of: "\u{200B}" as Character) == 0)
        #expect(Cells.width(of: "\u{7}" as Character) == 0)
        #expect(Cells.width(of: "─" as Character) == 1)

        #expect(Cells.width(of: "naïve café") == 10)
        #expect(Cells.width(of: "日本語") == 6)
        #expect(Cells.width(of: "") == 0)
        // A tab runs to the next stop from wherever it starts.
        #expect(Cells.width(of: "a\tb") == 9)
        #expect(Cells.width(of: "a\tb", tab: 4) == 5)
        #expect(Cells.width(of: "\tb", tab: 4, from: 3) == 2)
    }

    @Test func textIsCutToFit() {
        #expect(Cells.fit("hello", 5) == "hello")
        #expect(Cells.fit("hello world", 8) == "hello w…")
        #expect(Cells.fit("hello world", 8, ellipsis: false) == "hello wo")
        #expect(Cells.fit("abc", 1) == "…")
        #expect(Cells.fit("a", 1) == "a")
        #expect(Cells.fit("abc", 0) == "")
        // A wide character is never cut in half: the mark takes the cell it leaves.
        #expect(Cells.fit("日本語テキスト", 5) == "日本…")
        #expect(Cells.fit("日本語テキスト", 6) == "日本…")
        #expect(Cells.fit("日本語", 6) == "日本語")
        for width in 0...12 { #expect(Cells.width(of: Cells.fit("naïve 日本語 text", width)) <= width) }
    }

    @Test func columnsAreExactlyAsWideAsAsked() {
        #expect(Cells.column("ab", 5) == "ab   ")
        #expect(Cells.column("ab", 5, .trailing) == "   ab")
        #expect(Cells.column("ab", 5, .center) == " ab  ")
        #expect(Cells.column("abcdef", 4) == "abc…")
        #expect(Cells.column("日本語", 5) == "日本…")
        #expect(Cells.column("日本", 5) == "日本 ")
        #expect(Cells.column("anything", 0) == "")
        for text in ["", "a", "日本語テキスト", "naïve café ✓"] {
            for width in 1...9 { #expect(Cells.width(of: Cells.column(text, width)) == width) }
        }
    }

    @Test func longLinesAreWrapped() {
        #expect(Cells.rowStarts("abcdefghij", width: 4) == [0, 4, 8])
        #expect(Cells.rowStarts("abcd", width: 4) == [0])
        #expect(Cells.rowStarts("", width: 4) == [0])
        // The third character would straddle the edge, so it starts the next row.
        #expect(Cells.rowStarts("日本語", width: 5) == [0, 2])
        #expect(Cells.rowStarts("\tab", width: 4, tab: 4) == [0, 1])
        #expect(Cells.rowStarts("a\tb", width: 4, tab: 4) == [0, 2])
        // Too narrow for a wide character at all: one to a row, rather than none.
        #expect(Cells.rowStarts("日本", width: 1) == [0, 1])
        #expect(Cells.rowStarts("abc", width: 0) == [0])
        #expect(Cells.expandTabs("a\tb", tab: 4) == "a   b")
        #expect(Cells.expandTabs("\t\tx", tab: 2) == "    x")
        #expect(Cells.expandTabs("ab\tc", tab: 4, from: 1) == "ab c")
    }

    @Test func escapeSequencesAreTakenOut() {
        var filter = OutputFilter()
        #expect(filter.clean("\u{1B}[31mred\u{1B}[0m plain") == "red plain")
        #expect(filter.clean("\u{1B}[2J\u{1B}[H\u{1B}[?25lhidden cursor") == "hidden cursor")
        // A window title, ended either way, and a link.
        #expect(filter.clean("\u{1B}]0;title\u{7}text") == "text")
        #expect(filter.clean("\u{1B}]8;;http://example.com\u{1B}\\link\u{1B}]8;;\u{1B}\\") == "link")
        #expect(filter.clean("\u{1B}Pdevice\u{1B}\\after") == "after")
        #expect(filter.clean("\u{1B}(Bcharset") == "charset")
        // Other controls go; the ones that shape lines stay for the line model.
        #expect(filter.clean("a\u{7}b\u{0}c\u{7F}d") == "abcd")
        #expect(filter.clean("a\tb\r\nc\u{8}") == "a\tb\r\nc\u{8}")
        #expect(filter.clean("日本語 ✓ café") == "日本語 ✓ café")
    }

    @Test func aSequenceSplitAcrossPiecesIsStillTakenOut() {
        let whole = "one \u{1B}[1;31mtwo\u{1B}[0m \u{1B}]0;a title\u{1B}\\three"
        for cut in 0...whole.unicodeScalars.count {
            var filter = OutputFilter()
            let scalars = Array(whole.unicodeScalars)
            var first = String.UnicodeScalarView(), second = String.UnicodeScalarView()
            first.append(contentsOf: scalars[..<cut])
            second.append(contentsOf: scalars[cut...])
            #expect(filter.clean(String(first)) + filter.clean(String(second)) == "one two three")
        }
    }
}
