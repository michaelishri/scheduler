import Foundation

/// Text measured in terminal cells. A character takes one cell, two (CJK, emoji) or none (accents
/// that sit on the character before).
public enum Cells {
    /// How many cells a character takes.
    public static func width(of character: Character) -> Int {
        if let ascii = character.asciiValue { return ascii < 0x20 || ascii == 0x7F ? 0 : 1 }
        var width = 0
        var first = true
        for scalar in character.unicodeScalars {
            // "Show as emoji": the character before it is drawn wide.
            if scalar.value == 0xFE0F { width = 2 }
            if first {
                width = self.width(of: scalar)
                first = false
            }
        }
        return width
    }

    private static func width(of scalar: Unicode.Scalar) -> Int {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control, .lineSeparator, .paragraphSeparator: return 0
        default: break
        }
        if scalar.properties.isEmojiPresentation { return 2 }
        return isWide(scalar.value) ? 2 : 1
    }

    /// East Asian wide and full-width characters that are not emoji.
    private static func isWide(_ value: UInt32) -> Bool {
        guard value >= 0x1100 else { return false }
        switch value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1B000...0x1B2FF, 0x1F200...0x1F2FF,
             0x20000...0x3FFFD:
            return true
        default:
            return false
        }
    }

    /// How many cells a piece of text takes on one line. A tab runs to the next multiple of `tab`.
    public static func width(of text: some StringProtocol, tab: Int = 8, from start: Int = 0) -> Int {
        var cell = start
        for character in text { cell += advance(character, at: cell, tab: tab) }
        return cell - start
    }

    /// How far a character moves the pen when drawn at `cell`.
    public static func advance(_ character: Character, at cell: Int, tab: Int) -> Int {
        character == "\t" ? max(tab, 1) - cell % max(tab, 1) : width(of: character)
    }

    /// The text cut to fit `width` cells. A cut is marked with "…".
    public static func fit(_ text: some StringProtocol, _ width: Int, ellipsis: Bool = true) -> String {
        guard width > 0 else { return "" }
        var result = "", used = 0
        // What fits with a cell to spare, which is where the mark goes if there is a cut.
        var short = ""
        for character in text {
            let wide = self.width(of: character)
            if used + wide > width { return ellipsis ? short + "…" : result }
            result.append(character)
            used += wide
            if used <= width - 1 { short = result }
        }
        return result
    }

    public enum Alignment: Sendable { case leading, trailing, center }

    /// The text in exactly `width` cells: cut if too long, padded with spaces if too short.
    public static func column(_ text: some StringProtocol, _ width: Int, _ alignment: Alignment = .leading) -> String {
        guard width > 0 else { return "" }
        let fitted = fit(text, width)
        let space = width - self.width(of: fitted)
        guard space > 0 else { return fitted }
        switch alignment {
        case .leading: return fitted + String(repeating: " ", count: space)
        case .trailing: return String(repeating: " ", count: space) + fitted
        case .center: return String(repeating: " ", count: space / 2) + fitted + String(repeating: " ", count: space - space / 2)
        }
    }

    /// Where each row starts when a line is wrapped to `width` cells, as character offsets into the
    /// line. There is always a first row, starting at 0. A character that does not fit at the end
    /// of a row starts the next one.
    public static func rowStarts(_ line: some StringProtocol, width: Int, tab: Int = 8) -> [Int] {
        var starts = [0]
        guard width > 0 else { return starts }
        var cell = 0
        for (offset, character) in line.enumerated() {
            let step = advance(character, at: cell, tab: tab)
            if cell > 0, cell + step > width {
                starts.append(offset)
                cell = 0
                // A tab at the start of a row runs from cell 0 again.
                cell += advance(character, at: 0, tab: tab)
            } else {
                cell += step
            }
        }
        return starts
    }

    /// A line with its tabs replaced by the spaces they stand for, starting at cell `start`.
    public static func expandTabs(_ line: some StringProtocol, tab: Int, from start: Int = 0) -> String {
        var result = "", cell = start
        for character in line {
            let step = advance(character, at: cell, tab: tab)
            if character == "\t" { result += String(repeating: " ", count: step) } else { result.append(character) }
            cell += step
        }
        return result
    }
}

/// Takes what must not reach the screen out of a job's output: escape sequences (colours, cursor
/// movement, window titles) and control characters. Line breaks, carriage returns, backspaces and
/// tabs are passed on for `LogLines` to act on. A sequence may arrive split across pieces.
public struct OutputFilter: Sendable {
    private enum State { case text, escape, csi, osc, oscEscape, string, stringEscape }
    private var state = State.text

    public init() {}

    public mutating func clean(_ piece: some StringProtocol) -> String {
        var result = String.UnicodeScalarView()
        for scalar in piece.unicodeScalars {
            let value = scalar.value
            switch state {
            case .text:
                switch value {
                case 0x1B: state = .escape
                case 0x9B: state = .csi
                case 0x9D: state = .osc
                case 0x0A, 0x0D, 0x08, 0x09: result.append(scalar)
                case 0..<0x20, 0x7F, 0x80..<0xA0: break
                default: result.append(scalar)
                }
            case .escape:
                switch value {
                case 0x5B: state = .csi // [
                case 0x5D: state = .osc // ]
                case 0x50, 0x58, 0x5E, 0x5F: state = .string // P X ^ _
                case 0x20...0x2F: break // more of the same sequence follows
                default: state = .text
                }
            case .csi:
                // Parameters and intermediates, then one final byte.
                if (0x40...0x7E).contains(value) { state = .text }
            case .osc:
                if value == 0x07 || value == 0x9C { state = .text } else if value == 0x1B { state = .oscEscape }
            case .oscEscape:
                state = value == 0x5C ? .text : .osc
            case .string:
                if value == 0x9C { state = .text } else if value == 0x1B { state = .stringEscape }
            case .stringEscape:
                state = value == 0x5C ? .text : .string
            }
        }
        return String(result)
    }
}
