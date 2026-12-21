import Foundation

public struct TerminalStyle: Equatable, Sendable {
    public var fg: Int?, bg: Int?
    public var bold = false, dim = false, italic = false, underline = false, strike = false, inverse = false
    public init() {}

    mutating func apply(_ parameters: String) {
        var codes = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }[...]
        while let n = codes.popFirst() {
            switch n {
            case 0: self = Self()
            case 1: bold = true
            case 2: dim = true
            case 3: italic = true
            case 4: underline = true
            case 7: inverse = true
            case 9: strike = true
            case 22: bold = false; dim = false
            case 23: italic = false
            case 24: underline = false
            case 27: inverse = false
            case 29: strike = false
            case 30...37: fg = n - 30
            case 90...97: fg = n - 90 + 8
            case 40...47: bg = n - 40
            case 100...107: bg = n - 100 + 8
            case 39: fg = nil
            case 49: bg = nil
            case 38, 48:
                let mode = codes.popFirst()
                var color: Int
                if mode == 5, let index = codes.popFirst(), (0...255).contains(index) {
                    color = index
                } else if mode == 2, codes.count >= 3 {
                    // Offset true colour to distinguish it from palette indices.
                    color = 256 + codes.prefix(3).reduce(0) { $0 * 256 + Int(UInt8(clamping: $1)) }
                    codes.removeFirst(3)
                } else { return }
                if n == 38 { fg = color } else { bg = color }
            default: break
            }
        }
    }
}

/// Retains only the current mutable line. Completed lines belong to the caller.
public struct TerminalOutput {
    public struct Glyph: Equatable {
        public var character: Character
        public var style: TerminalStyle
        public init(_ character: Character, _ style: TerminalStyle = .init()) {
            self.character = character
            self.style = style
        }
    }
    public typealias Line = [Glyph]
    public private(set) var line = Line()
    private var column = 0
    private var style = TerminalStyle()
    private enum State { case text, escape, csi, payload, terminator, intermediate }
    private var state = State.text
    private var parameters = ""
    public init() {}

    public mutating func feed(_ input: String, completed: (Line) -> Void) {
        for c in input {
            if c == "\n" || c == "\r\n" {
                completed(line)
                line.removeAll(keepingCapacity: true)
                column = 0
                state = .text
                continue
            }
            switch state {
            case .payload, .terminator:
                if c == "\u{7}" || c == "\u{9c}" || (state == .terminator && c == "\\") { state = .text }
                else { state = c == "\u{1b}" ? .terminator : .payload }
            case .escape, .intermediate:
                switch c {
                case "[": state = .csi; parameters = ""
                case "]", "P", "_", "^", "X": state = .payload
                case " "..."/": state = .intermediate
                default: state = .text
                }
            case .csi:
                if ("@"..."~").contains(c) {
                    if c == "m" { style.apply(parameters) }
                    if c == "K" {
                        switch parameters {
                        case "", "0": line.removeSubrange(column...)
                        case "1":
                            for i in 0..<min(column + 1, line.count) { line[i] = Glyph(" ") }
                        case "2": line = Array(repeating: Glyph(" "), count: column)
                        default: break
                        }
                    }
                    state = .text
                } else if parameters.count < 256 { parameters.append(c) }
            case .text:
                switch c {
                case "\u{1b}": state = .escape
                case "\u{9b}": state = .csi; parameters = ""
                case "\u{9d}", "\u{90}", "\u{9f}", "\u{9e}": state = .payload
                case "\r": column = 0
                case "\u{8}": column = max(0, column - 1)
                default:
                    if c != "\t", let value = c.unicodeScalars.first?.value, value < 32 || (127...159).contains(value) { continue }
                    if column == line.count { line.append(Glyph(c, style)) }
                    else { line[column] = Glyph(c, style) }
                    column += 1
                }
            }
        }
    }

    public static func clean(_ input: String) -> String {
        var parser = Self(), result = ""
        parser.feed(input) { result += String($0.map(\.character)) + "\n" }
        return result + String(parser.line.map(\.character))
    }
}

public enum PipeTable {
    public typealias Row = [TerminalOutput.Line]
    public enum Alignment { case left, center, right }

    public static func row(_ line: TerminalOutput.Line) -> Row? {
        guard line.contains(where: { $0.character == "|" }) else { return nil }
        var cells: Row = [[]]
        var escaped = false
        for glyph in line {
            if glyph.character == "|", !escaped { cells.append([]) }
            else {
                if escaped && glyph.character == "|" { cells[cells.count - 1].removeLast() }
                cells[cells.count - 1].append(glyph)
            }
            escaped = !escaped && glyph.character == "\\"
        }
        guard cells.count > 1 else { return nil }
        cells = cells.map { cell in
            guard let first = cell.firstIndex(where: { !$0.character.isWhitespace }),
                  let last = cell.lastIndex(where: { !$0.character.isWhitespace }) else { return [] }
            return Array(cell[first...last])
        }
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if cells.last?.isEmpty == true { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    public static func alignment(_ row: Row) -> [Alignment]? {
        var result = [Alignment]()
        for cell in row {
            var text = String(cell.map(\.character))
            let left = text.hasPrefix(":"), right = text.hasSuffix(":")
            if left { text.removeFirst() }
            if right && !text.isEmpty { text.removeLast() }
            guard text.count >= 3, text.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(right ? (left ? .center : .right) : .left)
        }
        return result
    }
}
