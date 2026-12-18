import Foundation
import Testing
@testable import SchedulerTUI

@Suite struct LogLinesTests {
    @Test func piecesBecomeLines() {
        var log = LogLines()
        #expect(log.isEmpty && log.count == 0)
        log.append("one\ntw")
        #expect(log.lines == ["one", "tw"] && log.count == 2)
        log.append("o\nthree\n")
        #expect(log.lines == ["one", "two", "three", ""])
        // The empty line after the last line break is not a line of output.
        #expect(log.count == 3 && !log.isEmpty)
        log.append("\n")
        #expect(log.count == 4)
        #expect(LogLines("a\r\nb\r\n").lines == ["a", "b", ""])
    }

    @Test func whatProgramsDoToALineIsDone() {
        // A progress display writes over its own line.
        #expect(LogLines("10%\r50%\r100%\ndone\n").lines == ["100%", "done", ""])
        // Even when the pieces fall between the return and what follows it.
        var log = LogLines()
        log.append("working\r")
        #expect(log.lines == ["working"])
        log.append("\n")
        #expect(log.lines == ["working", ""])
        log.append("first\r")
        log.append("second")
        #expect(log.lines == ["working", "second"])

        #expect(LogLines("abc\u{8}\u{8}d").lines == ["ad"])
        #expect(LogLines("\u{8}\u{8}x").lines == ["x"])
        #expect(LogLines("a\tb").lines == ["a       b"])
        #expect(LogLines("\u{1B}[32mok\u{1B}[0m\n").lines == ["ok", ""])
        var split = LogLines()
        split.append("\u{1B}[3")
        split.append("2mok")
        #expect(split.lines == ["ok"])
    }

    @Test func longLinesAreWrappedToTheView() {
        let log = LogLines("short\n" + String(repeating: "x", count: 25) + "\n日本語日本語\n")
        #expect(log.rows(of: 0, width: 10) == ["short"])
        #expect(log.rows(of: 1, width: 10).map(\.count) == [10, 10, 5])
        #expect(log.rows(of: 2, width: 5) == ["日本", "語日", "本語"])
        #expect(log.rows(of: 1, width: 0).count == 1)
    }

    private func numbered(_ count: Int) -> LogLines {
        LogLines((0..<count).map { "line \($0)\n" }.joined())
    }

    @Test func theViewFollowsTheEndOrStaysWhereItWasPut() {
        let log = numbered(10)
        let end = log.end(width: 80, height: 4)
        #expect(end == LogLines.Place(line: 6))
        #expect(log.visible(from: end, width: 80, height: 4) == ["line 6", "line 7", "line 8", "line 9"])
        #expect(log.visible(from: LogLines.Place(), width: 80, height: 4) == ["line 0", "line 1", "line 2", "line 3"])
        // Less output than the view is tall: it starts at the top.
        #expect(log.end(width: 80, height: 40) == LogLines.Place())
        #expect(log.visible(from: LogLines.Place(), width: 80, height: 40).count == 10)
        #expect(LogLines().end(width: 80, height: 4) == LogLines.Place())
        #expect(LogLines().visible(from: LogLines.Place(), width: 80, height: 4).isEmpty)

        #expect(log.move(end, by: -3, width: 80, height: 4) == LogLines.Place(line: 3))
        #expect(log.move(LogLines.Place(line: 3), by: 2, width: 80, height: 4) == LogLines.Place(line: 5))
        // Never past either end.
        #expect(log.move(LogLines.Place(line: 1), by: -5, width: 80, height: 4) == LogLines.Place())
        #expect(log.move(LogLines.Place(line: 3), by: 100, width: 80, height: 4) == end)
        #expect(log.move(LogLines.Place(line: 99, row: 7), by: 0, width: 80, height: 4) == end)

        #expect(log.progress(of: LogLines.Place(), width: 80, height: 4) == 0)
        #expect(log.progress(of: end, width: 80, height: 4) == 1)
        #expect(log.progress(of: LogLines.Place(line: 3), width: 80, height: 4) == 0.5)
        #expect(log.progress(of: LogLines.Place(), width: 80, height: 40) == 1)
    }

    @Test func movingCountsWrappedRows() {
        // Three rows, one row, three rows at a width of 10.
        let long = String(repeating: "x", count: 25)
        let log = LogLines("\(long)\nshort\n\(long)\n")
        let end = log.end(width: 10, height: 2)
        #expect(end == LogLines.Place(line: 2, row: 1))
        #expect(log.visible(from: end, width: 10, height: 2).map(\.count) == [10, 5])
        #expect(log.move(end, by: -1, width: 10, height: 2) == LogLines.Place(line: 2, row: 0))
        #expect(log.move(end, by: -2, width: 10, height: 2) == LogLines.Place(line: 1, row: 0))
        #expect(log.move(end, by: -3, width: 10, height: 2) == LogLines.Place(line: 0, row: 2))
        #expect(log.move(end, by: -6, width: 10, height: 2) == LogLines.Place())
        #expect(log.move(LogLines.Place(), by: 4, width: 10, height: 2) == LogLines.Place(line: 2, row: 0))
        #expect(log.visible(from: LogLines.Place(line: 0, row: 2), width: 10, height: 3).map(\.count) == [5, 5, 10])
        // Every step down and then up comes back to where it started.
        var place = LogLines.Place()
        var seen = [place]
        for _ in 0..<5 {
            place = log.move(place, by: 1, width: 10, height: 2)
            seen.append(place)
        }
        #expect(seen.last == end)
        for expected in seen.reversed().dropFirst() {
            place = log.move(place, by: -1, width: 10, height: 2)
            #expect(place == expected)
        }
    }

    @Test func aLargeLogIsQuickToAddToAndToShow() {
        var log = LogLines()
        let line = String(repeating: "0123456789", count: 10) + "\n"
        let clock = ContinuousClock()
        let adding = clock.measure {
            for _ in 0..<500 { log.append(String(repeating: line, count: 100)) }
        }
        #expect(log.count == 50_000)
        let showing = clock.measure {
            for _ in 0..<100 {
                let end = log.end(width: 80, height: 40)
                _ = log.visible(from: end, width: 80, height: 40)
                _ = log.progress(of: end, width: 80, height: 40)
            }
        }
        // 5 MB of output; a frame of it. Generous limits: these are for a debug build on a busy Mac.
        #expect(adding < .seconds(20))
        #expect(showing < .seconds(2))
    }
}
