import Foundation

/// A run's output as lines, built up from the pieces it arrives in, and the part of it on screen.
///
/// What is kept is safe to draw: escape sequences are gone, tabs are spaces, a carriage return
/// starts the line again (as progress displays expect) and a backspace takes a character away.
public struct LogLines: Sendable {
    /// The lines so far. The last is the one being written and may be empty.
    public private(set) var lines: [String] = [""]
    /// Each line's width in cells.
    private var widths: [Int] = [0]
    private var filter = OutputFilter()
    private var returned = false
    public var tab = 8

    public init() {}

    public init(_ text: String) {
        append(text)
    }

    public var isEmpty: Bool { lines.count == 1 && lines[0].isEmpty }

    /// The number of lines, not counting an empty last line after a final line break.
    public var count: Int { lines.last?.isEmpty == true ? lines.count - 1 : lines.count }

    public mutating func append(_ piece: some StringProtocol) {
        for character in filter.clean(piece) {
            switch character {
            case "\n", "\r\n":
                returned = false
                lines.append("")
                widths.append(0)
            case "\r":
                returned = true
            default:
                if returned {
                    // The line starts again from its first cell.
                    returned = false
                    lines[lines.count - 1] = ""
                    widths[widths.count - 1] = 0
                }
                let last = lines.count - 1
                switch character {
                case "\u{8}":
                    if let removed = lines[last].popLast() { widths[last] -= Cells.width(of: removed) }
                case "\t":
                    let step = Cells.advance(character, at: widths[last], tab: tab)
                    lines[last] += String(repeating: " ", count: step)
                    widths[last] += step
                default:
                    lines[last].append(character)
                    widths[last] += Cells.width(of: character)
                }
            }
        }
    }

    /// How many rows a line takes at a width. Close enough for a scroll position; exact unless a
    /// wide character falls on the edge.
    private func rowCount(_ line: Int, width: Int) -> Int {
        max(1, (widths[line] + width - 1) / max(width, 1))
    }

    /// The rows of one line, wrapped.
    public func rows(of line: Int, width: Int) -> [Substring] {
        let text = lines[line]
        // Nothing to work out for the common case.
        guard widths[line] > width, width > 0 else { return [text[...]] }
        let starts = Cells.rowStarts(text, width: width)
        var result: [Substring] = []
        var index = text.startIndex
        for (number, start) in starts.enumerated() {
            let end = number + 1 < starts.count ? text.index(index, offsetBy: starts[number + 1] - start) : text.endIndex
            result.append(text[index..<end])
            index = end
        }
        return result
    }

    /// A place in the output: a row of a line.
    public struct Place: Equatable, Sendable {
        public var line: Int
        public var row: Int

        public init(line: Int = 0, row: Int = 0) {
            self.line = line
            self.row = row
        }
    }

    /// The top row to show so that the end of the output is on the last row of a view `height` rows tall.
    public func end(width: Int, height: Int) -> Place {
        var remaining = height
        var line = count - 1
        guard line >= 0 else { return Place() }
        while true {
            let rows = self.rows(of: line, width: width).count
            if rows >= remaining { return Place(line: line, row: rows - remaining) }
            remaining -= rows
            if line == 0 { return Place() }
            line -= 1
        }
    }

    /// `place` moved by a number of rows (negative is up), kept within the output: never above its
    /// first row, never below `end`.
    public func move(_ place: Place, by rows: Int, width: Int, height: Int) -> Place {
        guard count > 0 else { return Place() }
        var place = Place(line: min(max(place.line, 0), count - 1), row: max(place.row, 0))
        var left = rows
        while left < 0 {
            if place.row > 0 {
                let step = min(place.row, -left)
                place.row -= step
                left += step
            } else if place.line > 0 {
                place.line -= 1
                place.row = self.rows(of: place.line, width: width).count
            } else {
                break
            }
        }
        while left > 0 {
            let rows = self.rows(of: place.line, width: width).count
            if place.row + left < rows {
                place.row += left
                left = 0
            } else if place.line + 1 < count {
                left -= rows - place.row
                place.line += 1
                place.row = 0
            } else {
                place.row = rows - 1
                break
            }
        }
        if place.row >= self.rows(of: place.line, width: width).count { place.row = max(0, self.rows(of: place.line, width: width).count - 1) }
        let end = self.end(width: width, height: height)
        return isAfter(place, end) ? end : place
    }

    private func isAfter(_ a: Place, _ b: Place) -> Bool {
        a.line > b.line || (a.line == b.line && a.row > b.row)
    }

    /// The rows on screen from `top`, at most `height` of them.
    public func visible(from top: Place, width: Int, height: Int) -> [Substring] {
        var result: [Substring] = []
        var line = min(max(top.line, 0), max(count - 1, 0)), row = top.row
        while result.count < height, line < count {
            let rows = self.rows(of: line, width: width)
            result += rows.dropFirst(row).prefix(height - result.count)
            line += 1
            row = 0
        }
        return result
    }

    /// How far down `top` is, from 0 (the start) to 1 (the end is on screen), for a scroll mark.
    public func progress(of top: Place, width: Int, height: Int) -> Double {
        guard count > 0, width > 0 else { return 1 }
        var total = 0, before = 0
        for line in 0..<count {
            if line == top.line { before = total + top.row }
            total += rowCount(line, width: width)
        }
        return total <= height ? 1 : min(1, Double(before) / Double(total - height))
    }
}
