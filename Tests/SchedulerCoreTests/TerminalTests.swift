import Testing
import SchedulerCore

@Test func terminalStreaming() {
    var p = TerminalOutput()
    p.feed("\u{1b}[1;38;2;255;") { _ in }
    p.feed("0;0mA\u{1b}[0mB\u{1b}[48;5;200mC") { _ in }
    #expect(p.line[0].style.bold)
    #expect(p.line[0].style.fg == 0xff0000 + 256)
    #expect(p.line[1].style == TerminalStyle())
    #expect(p.line[2].style.bg == 200)
    #expect(TerminalOutput.clean("old\rX\u{1b}[K\r\nab\u{8}c\u{1b}]0;title\u{7}") == "X\nac")
    #expect(TerminalOutput.clean("\u{1b}[31m| abc |\u{1b}[0m\n") == "| abc |\n")
}

@Test func tableRows() throws {
    func row(_ s: String) -> PipeTable.Row? { PipeTable.row(s.map { TerminalOutput.Glyph($0) }) }
    let cells = try #require(row("| hello\\|there | 界 |"))
    #expect(cells.map { String($0.map(\.character)) } == ["hello|there", "界"])
    #expect(PipeTable.alignment(try #require(row(":---: | ---:"))) == [.center, .right])
    #expect(PipeTable.alignment(cells) == nil)
    #expect(row("normal log") == nil)
}

@Test func terminalProgressAndStyles() {
    var parser = TerminalOutput()
    parser.feed("\u{1b}[91;44;2;3;4;7;9mX\u{1b}[22;23;24;27;29;39;49mY") { _ in }
    let s = parser.line[0].style
    #expect(s.fg == 9 && s.bg == 4)
    #expect(s.dim && s.italic && s.underline && s.inverse && s.strike)
    #expect(parser.line[1].style == TerminalStyle())
    #expect(TerminalOutput.clean("long\r\u{1b}[2Kok\r\n\u{1b}[?25l界") == "ok\n界")
    #expect(TerminalOutput.clean("\u{1b}]8;;https://example.org\u{1b}\\label\u{1b}]8;;\u{1b}\\") == "label")
}
