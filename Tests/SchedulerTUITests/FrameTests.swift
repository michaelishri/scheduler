import Foundation
import Testing
@testable import SchedulerTUI

@Suite struct FrameTests {
    @Test func textIsDrawnAndReadBack() {
        let frame = Frame(width: 12, height: 3)
        #expect(frame.lines == ["", "", ""])
        #expect(frame.put("hello", x: 1, y: 0) == 6)
        frame.put("日本語", x: 0, y: 1)
        frame.put("é✓", x: 10, y: 2)
        #expect(frame.lines == [" hello", "日本語", "          é✓"])
        #expect(frame.text == " hello\n日本語\n          é✓")
        // A wide character is one character over two cells.
        #expect(frame[0, 1].text == "日" && frame[1, 1].text == "" && frame[2, 1].text == "本")
        #expect(frame.find("本語") == Point(2, 1) && frame.find("hello") == Point(1, 0) && frame.find("nowhere") == nil)
        // A wide character that starts inside the area is read with it.
        #expect(frame.text(in: Rect(x: 2, y: 0, width: 3, height: 2)) == ["ell", "本語"])
        #expect(frame.text(in: Rect(x: 2, y: 0, width: 2, height: 2)) == ["el", "本"])
        // Outside the frame nothing is drawn, and nothing breaks.
        #expect(frame.put("far", x: 50, y: 0) == 53)
        frame.put("above", x: 0, y: -1)
        frame.put("below", x: 0, y: 3)
        #expect(frame[99, 99] == .blank)
        #expect(Frame(width: 0, height: 0).lines.isEmpty && Frame(width: -3, height: 2).lines == ["", ""])
    }

    @Test func drawingIsCutAtTheEdgeAndAtTheClip() {
        let frame = Frame(width: 8, height: 2)
        frame.put("abcdefghijkl", x: 3, y: 0)
        #expect(frame.line(0) == "   abcde")
        frame.put("xyz", x: -1, y: 1)
        #expect(frame.line(1) == "yz")
        // A clip keeps a view inside its own area.
        let clipped = Frame(width: 10, height: 1)
        clipped.put("0123456789", x: 0, y: 0, clip: Rect(x: 2, y: 0, width: 4, height: 1))
        #expect(clipped.line(0) == "  2345")
        // A wide character is not cut in half: it is left out.
        let wide = Frame(width: 5, height: 1)
        wide.put("日本語", x: 0, y: 0)
        #expect(wide.line(0) == "日本" && wide[4, 0].text == " ")
    }

    @Test func writingOverHalfAWideCharacterClearsTheOtherHalf() {
        let frame = Frame(width: 6, height: 1)
        frame.put("日本語", x: 0, y: 0)
        frame.put("x", x: 1, y: 0)
        #expect(frame.line(0) == " x本語" && frame[0, 0].text == " ")
        frame.put("y", x: 2, y: 0)
        #expect(frame.line(0) == " xy 語")
        frame.fill(Rect(x: 4, y: 0, width: 1, height: 1), "-")
        #expect(frame.line(0) == " xy -")
        #expect((0..<6).map { frame[$0, 0].text }.joined().count == 6)
    }

    @Test func stylesFillsAndRegions() {
        let frame = Frame(width: 10, height: 4)
        let accent = Style(Color(hex: 0x4FC1FF), bold: true)
        frame.fill(Rect(x: 0, y: 1, width: 10, height: 2), "·", style: Style(dim: true))
        frame.put("Run", x: 2, y: 1, style: accent)
        #expect(frame.lines == ["", "··Run·····", "··········", ""])
        #expect(frame.style(at: Point(2, 1)) == accent && frame.style(at: Point(0, 1)).dim && frame.style(at: Point(0, 0)) == .plain)
        frame.restyle(Rect(x: 0, y: 1, width: 10, height: 1)) { $0.inverse = true }
        #expect(frame.style(at: Point(2, 1)) == accent.with { $0.inverse = true })
        #expect(frame.line(1) == "··Run·····")
        // Bigger than the frame is cut to it.
        frame.fill(Rect(x: 8, y: 3, width: 50, height: 50), "#")
        #expect(frame.line(3) == "        ##")

        frame.region(Rect(x: 0, y: 0, width: 10, height: 4), "pane")
        frame.region(Rect(x: 2, y: 1, width: 3, height: 1), "run")
        frame.region(Rect(x: 20, y: 20, width: 3, height: 1), "off-screen")
        #expect(frame.hit(Point(3, 1))?.id == "run")
        #expect(frame.hit(Point(5, 1))?.id == "pane")
        #expect(frame.hit(Point(10, 1)) == nil)
        #expect(frame.regions.count == 2)
        #expect(Rect(x: 1, y: 1, width: 10, height: 5).inset(left: 2, top: 1, right: 3, bottom: 1) == Rect(x: 3, y: 2, width: 5, height: 3))
        #expect(Rect(x: 0, y: 0, width: 2, height: 2).inset(left: 5).isEmpty)
    }

    /// What is sent to the terminal, replayed on a blank screen of the same size, shows the frame.
    private func replay(_ output: String, onto screen: inout [[String]]) {
        var x = 0, y = 0
        let scalars = Array(output.unicodeScalars)
        var index = 0
        var pending = ""
        func flush() {
            for character in pending {
                let wide = Cells.width(of: character)
                guard y < screen.count, x + wide <= screen[y].count else { continue }
                screen[y][x] = String(character)
                if wide == 2 { screen[y][x + 1] = "" }
                x += wide
            }
            pending = ""
        }
        while index < scalars.count {
            guard scalars[index].value == 0x1B, index + 1 < scalars.count, scalars[index + 1] == "[" else {
                pending.unicodeScalars.append(scalars[index])
                index += 1
                continue
            }
            flush()
            var end = index + 2
            while end < scalars.count, !(0x40...0x7E).contains(scalars[end].value) { end += 1 }
            let body = String(String.UnicodeScalarView(scalars[(index + 2)..<end]))
            if scalars[end] == "H" {
                let parts = body.split(separator: ";").compactMap { Int($0) }
                y = parts[0] - 1
                x = parts[1] - 1
            } else if scalars[end] == "J" {
                for row in screen.indices { screen[row] = Array(repeating: " ", count: screen[row].count) }
            }
            index = end + 1
        }
        flush()
    }

    private func shown(_ screen: [[String]]) -> [String] {
        screen.map { row in
            var text = row.joined()
            while text.last == " " { text.removeLast() }
            return text
        }
    }

    @Test func onlyWhatChangedIsSentToTheTerminal() {
        var screen = Array(repeating: Array(repeating: "?", count: 20), count: 4)
        let first = Frame(width: 20, height: 4)
        first.put("Scheduler", x: 0, y: 0, style: Style(bold: true))
        first.put("日本語 running", x: 2, y: 2, style: Style(Color(hex: 0x4FC1FF)))
        let whole = first.output(after: nil)
        replay(whole, onto: &screen)
        #expect(shown(screen) == first.lines)
        #expect(whole.hasPrefix("\u{1B}[0m\u{1B}[2J"))
        #expect(whole.contains("\u{1B}[0;1m") && whole.contains("38;2;79;193;255"))
        #expect(whole.hasSuffix("\u{1B}[?25l"))

        // One word changes: only that word is sent.
        let second = Frame(width: 20, height: 4)
        second.put("Scheduler", x: 0, y: 0, style: Style(bold: true))
        second.put("日本語 stopped", x: 2, y: 2, style: Style(Color(hex: 0x4FC1FF)))
        let change = second.output(after: first)
        #expect(change.count < 40 && change.contains("stopped") && !change.contains("Scheduler") && !change.contains("\u{1B}[2J"))
        replay(change, onto: &screen)
        #expect(shown(screen) == second.lines)
        // Nothing changes: nothing is sent.
        #expect(second.output(after: second).isEmpty)
        // Something disappears: the cells it left are blanked.
        let third = Frame(width: 20, height: 4)
        third.put("Scheduler", x: 0, y: 0, style: Style(bold: true))
        replay(third.output(after: second), onto: &screen)
        #expect(shown(screen) == third.lines)
        // A frame of another size starts again from nothing.
        #expect(Frame(width: 10, height: 2).output(after: third).hasPrefix("\u{1B}[0m\u{1B}[2J"))
    }

    @Test func theCursorIsShownOnlyWhereTextIsTyped() {
        let field = Frame(width: 10, height: 2)
        field.cursor = Point(3, 1)
        #expect(field.output(after: nil).hasSuffix("\u{1B}[2;4H\u{1B}[?25h"))
        let plain = Frame(width: 10, height: 2)
        #expect(plain.output(after: field) == "\u{1B}[?25l")
        #expect(plain.output(after: plain).isEmpty)
        // Unchanged text, cursor moved: only the cursor is sent.
        let moved = Frame(width: 10, height: 2)
        moved.cursor = Point(4, 1)
        #expect(moved.output(after: field) == "\u{1B}[2;5H\u{1B}[?25h")
    }

    @Test func coloursAreSentAsTheTerminalCanShowThem() {
        let frame = Frame(width: 4, height: 1)
        frame.put("ab", x: 0, y: 0, style: Style(Color(hex: 0xFF0000), on: Color(hex: 0x1B2338), underline: true))
        #expect(frame.output(after: nil, depth: .trueColor).contains("\u{1B}[0;4;38;2;255;0;0;48;2;27;35;56m"))
        #expect(frame.output(after: nil, depth: .indexed256).contains("\u{1B}[0;4;38;5;196;48;5;"))
        #expect(frame.output(after: nil, depth: .none).contains("\u{1B}[0;4m"))
        #expect(Frame.indexed(255, 255, 255) == 231 && Frame.indexed(0, 0, 0) == 16)
        #expect(Frame.indexed(128, 128, 128) == 244)

        #expect(ColorDepth.detect(["TERM": "xterm-256color"]) == .indexed256)
        #expect(ColorDepth.detect(["TERM": "xterm-256color", "COLORTERM": "truecolor"]) == .trueColor)
        #expect(ColorDepth.detect(["TERM": "xterm-ghostty"]) == .trueColor)
        #expect(ColorDepth.detect(["TERM": "xterm-256color", "TERM_PROGRAM": "Apple_Terminal"]) == .indexed256)
        #expect(ColorDepth.detect(["TERM": "xterm-256color", "COLORTERM": "truecolor", "NO_COLOR": "1"]) == .none)
        #expect(ColorDepth.detect(["TERM": "dumb"]) == .none && ColorDepth.detect([:]) == .none)
    }

    @Test func outputNeverWaitsForTheTerminal() {
        var backlog = OutputBacklog()
        var taken: [UInt8] = []
        // A terminal that takes everything.
        backlog.add("hello")
        #expect(backlog.drain { taken.append(contentsOf: $0); return $0.count } == .empty && backlog.isEmpty && taken == Array("hello".utf8))
        // One that takes three bytes at a time, and then no more for now: the rest is kept, in order.
        backlog.add("abcdefgh")
        var room = 2
        let slow: (UnsafeRawBufferPointer) -> Int = { bytes in
            guard room > 0 else {
                errno = EAGAIN
                return -1
            }
            room -= 1
            let count = min(3, bytes.count)
            taken.append(contentsOf: bytes.prefix(count))
            return count
        }
        taken = []
        #expect(backlog.drain(slow) == .waiting && backlog.count == 2 && taken == Array("abcdef".utf8))
        backlog.add("ij")
        room = 5
        #expect(backlog.drain(slow) == .empty && taken == Array("abcdefghij".utf8))
        // An interrupted write is tried again; a terminal that is gone ends it, with nothing kept.
        backlog.add("xyz")
        var interrupted = false
        #expect(backlog.drain { bytes in
            if !interrupted {
                interrupted = true
                errno = EINTR
                return -1
            }
            return bytes.count
        } == .empty)
        backlog.add("lost")
        #expect(backlog.drain { _ in
            errno = EIO
            return -1
        } == .failed && backlog.isEmpty)
    }
}
