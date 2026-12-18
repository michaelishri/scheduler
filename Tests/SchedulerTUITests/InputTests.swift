import Foundation
import Testing
@testable import SchedulerTUI

@Suite struct InputTests {
    private func events(_ text: String) -> [Event] {
        var parser = InputParser()
        return parser.feed(Array(text.utf8)) + parser.flush()
    }

    private func keys(_ text: String) -> [KeyPress] {
        events(text).compactMap { if case .key(let press) = $0 { press } else { nil } }
    }

    @Test func typedCharacters() {
        #expect(keys("ab Z") == ["a", "b", " ", "Z"])
        #expect(keys("é日😀") == ["é", "日", "😀"])
        // A character made of several code points arrives whole.
        #expect(keys("e\u{301}x") == [KeyPress(.character("e\u{301}")), "x"])
        #expect(keys("👨‍👩‍👧!") == [KeyPress(.character("👨‍👩‍👧")), "!"])
        #expect(keys("a").first?.typed == "a")
        #expect(KeyPress.control("a").typed == nil && KeyPress.alt("a").typed == nil && KeyPress(.enter).typed == nil)
        #expect(KeyPress(.character("A"), .shift).typed == "A")
    }

    @Test func theKeysWithNamesAndControl() {
        #expect(keys("\r") == [KeyPress(.enter)])
        #expect(keys("\t") == [KeyPress(.tab)])
        #expect(keys("\u{7F}") == [KeyPress(.backspace)])
        #expect(keys("\u{1B}") == [KeyPress(.escape)])
        #expect(keys("\u{1}\u{13}\u{1A}") == [.control("a"), .control("s"), .control("z")])
        #expect(keys("\u{3}") == [.control("c")])
        #expect(keys("\u{0}") == [KeyPress(.character(" "), .control)])
        #expect(keys("\u{1B}[A\u{1B}[B\u{1B}[C\u{1B}[D") == [KeyPress(.up), KeyPress(.down), KeyPress(.right), KeyPress(.left)])
        #expect(keys("\u{1B}OA\u{1B}OD\u{1B}OH\u{1B}OF") == [KeyPress(.up), KeyPress(.left), KeyPress(.home), KeyPress(.end)])
        #expect(keys("\u{1B}[H\u{1B}[F\u{1B}[1~\u{1B}[4~") == [KeyPress(.home), KeyPress(.end), KeyPress(.home), KeyPress(.end)])
        #expect(keys("\u{1B}[5~\u{1B}[6~\u{1B}[3~\u{1B}[2~") == [KeyPress(.pageUp), KeyPress(.pageDown), KeyPress(.delete), KeyPress(.insert)])
        #expect(keys("\u{1B}OP\u{1B}[15~\u{1B}[24~") == [KeyPress(.function(1)), KeyPress(.function(5)), KeyPress(.function(12))])
        #expect(keys("\u{1B}[Z") == [KeyPress(.tab, .shift)])
    }

    @Test func modifiers() {
        #expect(keys("\u{1B}[1;2A") == [KeyPress(.up, .shift)])
        #expect(keys("\u{1B}[1;5C") == [KeyPress(.right, .control)])
        #expect(keys("\u{1B}[1;3D") == [KeyPress(.left, .alt)])
        #expect(keys("\u{1B}[1;6H") == [KeyPress(.home, [.shift, .control])])
        #expect(keys("\u{1B}[3;5~") == [KeyPress(.delete, .control)])
        #expect(keys("\u{1B}[5;2~") == [KeyPress(.pageUp, .shift)])
        // Alt as a prefix: with a letter, with Enter, with Backspace, with a non-ASCII letter.
        #expect(keys("\u{1B}b\u{1B}f") == [.alt("b"), .alt("f")])
        #expect(keys("\u{1B}\r") == [KeyPress(.enter, .alt)])
        #expect(keys("\u{1B}\u{7F}") == [KeyPress(.backspace, .alt)])
        #expect(keys("\u{1B}é") == [.alt("é")])
        // Keys sent by code point: Ghostty, kitty and others, and xterm's own form.
        #expect(keys("\u{1B}[115;5u") == [.control("s")])
        #expect(keys("\u{1B}[97;3u") == [.alt("a")])
        #expect(keys("\u{1B}[13;2u") == [KeyPress(.enter, .shift)])
        #expect(keys("\u{1B}[27u") == [KeyPress(.escape)])
        #expect(keys("\u{1B}[9;5u") == [KeyPress(.tab, .control)])
        #expect(keys("\u{1B}[127;3u") == [KeyPress(.backspace, .alt)])
        #expect(keys("\u{1B}[97:65;2u") == [KeyPress(.character("a"), .shift)])
        #expect(keys("\u{1B}[27;5;115~") == [.control("s")])
        #expect(keys("\u{1B}[27;2;13~") == [KeyPress(.enter, .shift)])
    }

    @Test func aLoneEscapeIsToldFromTheStartOfASequence() {
        var parser = InputParser()
        // Escape arrives; nothing can be said yet.
        #expect(parser.feed([0x1B]).isEmpty && parser.isPending)
        // More arrives: it was an arrow key.
        #expect(parser.feed(Array("[A".utf8)) == [.key(KeyPress(.up))])
        #expect(!parser.isPending)
        // Escape arrives and nothing follows: the Escape key.
        #expect(parser.feed([0x1B]).isEmpty)
        #expect(parser.flush() == [.key(KeyPress(.escape))])
        #expect(parser.flush().isEmpty && !parser.isPending)
        // Escape twice in a row.
        #expect(keys("\u{1B}\u{1B}") == [KeyPress(.escape), KeyPress(.escape)])
        // Escape then a sequence, in one read.
        #expect(keys("\u{1B}\u{1B}[B") == [KeyPress(.escape), KeyPress(.down)])
        // Half a sequence that never finishes is dropped, and typing carries on.
        #expect(parser.feed(Array("\u{1B}[1;".utf8)).isEmpty)
        #expect(parser.flush().isEmpty)
        #expect(parser.feed(Array("x".utf8)) == [.key("x")])
        #expect(keys("\u{1B}[") == [.alt("[")])
    }

    @Test func everythingArrivesTheSameHoweverTheBytesAreSplit() {
        let text = "a\u{1B}[1;5Cé\u{1B}[<0;10;5M日\u{1B}[200~two\rlines\u{1B}[201~\u{1B}OP😀\u{1B}b\u{1B}]11;rgb:1e1e/1e1e/2e2e\u{1B}\\z"
        let bytes = Array(text.utf8)
        var whole = InputParser()
        let expected = whole.feed(bytes) + whole.flush()
        #expect(expected.count == 11)
        for cut in 1..<bytes.count {
            var parser = InputParser()
            let got = parser.feed(bytes[..<cut]) + parser.feed(bytes[cut...]) + parser.flush()
            #expect(got == expected, "split at \(cut)")
        }
        var single = InputParser()
        var got: [Event] = []
        for byte in bytes { got += single.feed([byte]) }
        #expect(got + single.flush() == expected)
    }

    @Test func pastesArriveWhole() {
        #expect(events("\u{1B}[200~echo one\r\techo two\r\n\u{1B}[201~") == [.paste("echo one\n\techo two\n")])
        // What looks like keys inside a paste is text.
        #expect(events("\u{1B}[200~\u{1B}[A\u{3}q\u{1B}[201~x") == [.paste("\u{1B}[A\u{3}q"), .key("x")])
        #expect(events("\u{1B}[200~\u{1B}[201~") == [.paste("")])
        #expect(events("a\u{1B}[200~日本\u{1B}[201~\u{1B}[200~b\u{1B}[201~") == [.key("a"), .paste("日本"), .paste("b")])
        // A paste that is still arriving is not keys.
        var parser = InputParser()
        #expect(parser.feed(Array("\u{1B}[200~half".utf8)).isEmpty)
        #expect(parser.flush().isEmpty && !parser.isPending)
        #expect(parser.feed(Array(" done\u{1B}[201~".utf8)) == [.paste("half done")])
    }

    @Test func theMouse() {
        #expect(events("\u{1B}[<0;10;5M") == [.mouse(Mouse(.press, .left, at: Point(9, 4)))])
        #expect(events("\u{1B}[<0;10;5m") == [.mouse(Mouse(.release, .left, at: Point(9, 4)))])
        #expect(events("\u{1B}[<2;1;1M") == [.mouse(Mouse(.press, .right, at: Point(0, 0)))])
        #expect(events("\u{1B}[<32;12;6M") == [.mouse(Mouse(.drag, .left, at: Point(11, 5)))])
        #expect(events("\u{1B}[<35;12;6M") == [.mouse(Mouse(.move, .none, at: Point(11, 5)))])
        #expect(events("\u{1B}[<64;3;4M\u{1B}[<65;3;4M") == [
            .mouse(Mouse(.wheelUp, .none, at: Point(2, 3))), .mouse(Mouse(.wheelDown, .none, at: Point(2, 3))),
        ])
        #expect(events("\u{1B}[<4;7;8M") == [.mouse(Mouse(.press, .left, at: Point(6, 7), modifiers: .shift))])
        #expect(events("\u{1B}[<16;7;8M") == [.mouse(Mouse(.press, .left, at: Point(6, 7), modifiers: .control))])
        // Wide windows: columns past 223 arrive as plain numbers.
        #expect(events("\u{1B}[<0;300;120M") == [.mouse(Mouse(.press, .left, at: Point(299, 119)))])
    }

    @Test func whatTheTerminalSaysAboutItself() {
        #expect(events("\u{1B}[I\u{1B}[O") == [.focus(true), .focus(false)])
        #expect(events("\u{1B}]11;rgb:ffff/ffff/ffff\u{7}") == [.background(red: 1, green: 1, blue: 1)])
        #expect(events("\u{1B}]11;rgb:00/80/ff\u{1B}\\") == [.background(red: 0, green: 128.0 / 255, blue: 1)])
        // Answers nobody here asked for, and keys nobody here knows, are stepped over.
        #expect(events("\u{1B}[?62;22c\u{1B}[24;80R\u{1B}[?2026;2$y\u{1B}]10;rgb:0/0/0\u{7}\u{1B}[1;1Xa") == [.key("a")])
        #expect(events("\u{1B}[Mabcx") == [.key("x")])
        #expect(events("\u{1B}Ozq") == [.key("q")])
        // Bytes that are not text at all.
        var parser = InputParser()
        #expect(parser.feed([0xFF, 0x61, 0xC3, 0x28, 0x62]).compactMap { if case .key(let press) = $0 { press.typed } else { nil } }.contains("a"))
    }
}
