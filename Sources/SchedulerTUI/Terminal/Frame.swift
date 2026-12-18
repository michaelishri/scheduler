import Foundation

/// A colour: the terminal's own default, or one of ours.
public enum Color: Equatable, Hashable, Sendable {
    /// Whatever the terminal uses for text or background when nothing is asked for.
    case standard
    case rgb(UInt8, UInt8, UInt8)

    public init(hex: UInt32) {
        self = .rgb(UInt8((hex >> 16) & 0xFF), UInt8((hex >> 8) & 0xFF), UInt8(hex & 0xFF))
    }
}

/// How a cell's text is drawn.
public struct Style: Equatable, Hashable, Sendable {
    public var foreground = Color.standard
    public var background = Color.standard
    public var bold = false
    public var dim = false
    public var italic = false
    public var underline = false
    public var inverse = false

    public init(
        _ foreground: Color = .standard, on background: Color = .standard,
        bold: Bool = false, dim: Bool = false, italic: Bool = false, underline: Bool = false, inverse: Bool = false
    ) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
    }

    public static let plain = Style()

    public func with(_ change: (inout Style) -> Void) -> Style {
        var copy = self
        change(&copy)
        return copy
    }
}

public struct Point: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int

    public init(_ x: Int, _ y: Int) {
        self.x = x
        self.y = y
    }
}

public struct Rect: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = max(width, 0)
        self.height = max(height, 0)
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    public func intersection(_ other: Rect) -> Rect {
        let left = max(x, other.x), top = max(y, other.y)
        return Rect(x: left, y: top, width: min(maxX, other.maxX) - left, height: min(maxY, other.maxY) - top)
    }

    /// This rectangle with its edges moved in by the given amounts.
    public func inset(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) -> Rect {
        Rect(x: x + left, y: y + top, width: width - left - right, height: height - top - bottom)
    }
}

/// One cell of the screen.
public struct Cell: Equatable, Sendable {
    /// The character drawn here. Empty for the right half of a wide character.
    public var text: String
    public var style: Style

    public static let blank = Cell(text: " ", style: .plain)
}

/// A screenful of cells that the screens draw into. What was drawn can be read back as text, which
/// is how the screens are tested, or sent to a terminal as the difference from the frame before.
public final class Frame {
    public let width: Int
    public let height: Int
    private(set) var cells: [Cell]
    /// Where the terminal's own cursor is shown: in a text field or the editor. Nil hides it.
    public var cursor: Point?
    /// The places that react to the mouse, in the order they were drawn. The last one under the pointer wins.
    public private(set) var regions: [(rect: Rect, id: String)] = []

    public init(width: Int, height: Int) {
        self.width = max(width, 0)
        self.height = max(height, 0)
        cells = Array(repeating: .blank, count: self.width * self.height)
    }

    public var bounds: Rect { Rect(x: 0, y: 0, width: width, height: height) }

    public subscript(x: Int, y: Int) -> Cell {
        guard x >= 0, x < width, y >= 0, y < height else { return .blank }
        return cells[y * width + x]
    }

    private func set(_ x: Int, _ y: Int, _ cell: Cell) {
        cells[y * width + x] = cell
    }

    /// Draws text on one row, starting at `x`, and returns the cell after its end. Nothing is drawn
    /// outside `clip` (or the frame). A wide character that would be cut in half is left out.
    @discardableResult
    public func put(_ text: some StringProtocol, x: Int, y: Int, style: Style = .plain, clip: Rect? = nil) -> Int {
        let area = (clip ?? bounds).intersection(bounds)
        var at = x
        guard y >= area.y, y < area.maxY else { return x + Cells.width(of: text) }
        for character in text {
            let wide = Cells.width(of: character)
            // Nothing to draw for a character that takes no cell.
            guard wide > 0 else { continue }
            if at >= area.x, at + wide <= area.maxX {
                repair(at, y)
                if wide == 2 { repair(at + 1, y) }
                set(at, y, Cell(text: String(character), style: style))
                if wide == 2 { set(at + 1, y, Cell(text: "", style: style)) }
            }
            at += wide
        }
        return at
    }

    /// Writing over half of a wide character leaves the other half as a space, not as a stray half.
    private func repair(_ x: Int, _ y: Int) {
        let cell = self[x, y]
        if cell.text.isEmpty, x > 0 {
            set(x - 1, y, Cell(text: " ", style: self[x - 1, y].style))
        } else if x + 1 < width, self[x + 1, y].text.isEmpty {
            set(x + 1, y, Cell(text: " ", style: self[x + 1, y].style))
        }
    }

    /// Fills an area with one character.
    public func fill(_ rect: Rect, _ character: Character = " ", style: Style = .plain) {
        let area = rect.intersection(bounds)
        guard !area.isEmpty else { return }
        let text = String(character)
        for y in area.y..<area.maxY {
            for x in area.x..<area.maxX {
                repair(x, y)
                set(x, y, Cell(text: text, style: style))
            }
        }
    }

    /// Changes how an area is drawn without changing what is in it.
    public func restyle(_ rect: Rect, _ change: (inout Style) -> Void) {
        let area = rect.intersection(bounds)
        guard !area.isEmpty else { return }
        for y in area.y..<area.maxY {
            for x in area.x..<area.maxX { change(&cells[y * width + x].style) }
        }
    }

    /// Marks an area as reacting to the mouse.
    public func region(_ rect: Rect, _ id: String) {
        let area = rect.intersection(bounds)
        if !area.isEmpty { regions.append((area, id)) }
    }

    /// What is under the pointer, if anything reacts there.
    public func hit(_ point: Point) -> (id: String, rect: Rect)? {
        regions.last { $0.rect.contains(point) }.map { ($0.id, $0.rect) }
    }

    // MARK: Reading back

    /// One row as text, without the spaces after its last character.
    public func line(_ y: Int) -> String {
        guard y >= 0, y < height else { return "" }
        var text = ""
        for x in 0..<width { text += cells[y * width + x].text }
        while text.last == " " { text.removeLast() }
        return text
    }

    /// Every row as text.
    public var lines: [String] { (0..<height).map(line) }

    /// The whole frame as text, one row to a line.
    public var text: String { lines.joined(separator: "\n") }

    /// The text of part of a row.
    public func text(in rect: Rect) -> [String] {
        let area = rect.intersection(bounds)
        guard !area.isEmpty else { return [] }
        return (area.y..<area.maxY).map { y in
            var text = ""
            for x in area.x..<area.maxX { text += cells[y * width + x].text }
            while text.last == " " { text.removeLast() }
            return text
        }
    }

    /// The first place a piece of text is drawn, for tests that look at how it is drawn.
    public func find(_ needle: String) -> Point? {
        for y in 0..<height {
            // Cell by cell, since a wide character is one character and two cells.
            var row: [(text: String, x: Int)] = []
            for x in 0..<width where !cells[y * width + x].text.isEmpty { row.append((cells[y * width + x].text, x)) }
            let characters = needle.map(String.init)
            guard !characters.isEmpty, row.count >= characters.count else { continue }
            for start in 0...(row.count - characters.count) where zip(row[start...], characters).allSatisfy({ $0.0.text == $0.1 }) {
                return Point(row[start].x, y)
            }
        }
        return nil
    }

    public func style(at point: Point) -> Style { self[point.x, point.y].style }
}

/// How many colours the terminal shows.
public enum ColorDepth: Sendable {
    /// None: attributes such as bold and inverse only.
    case none
    case indexed256
    case trueColor

    public static func detect(_ environment: [String: String]) -> ColorDepth {
        if environment["NO_COLOR"].map({ !$0.isEmpty }) == true { return .none }
        let term = environment["TERM"] ?? ""
        if term.isEmpty || term == "dumb" { return .none }
        let colorTerm = (environment["COLORTERM"] ?? "").lowercased()
        if colorTerm == "truecolor" || colorTerm == "24bit" { return .trueColor }
        // Apple's Terminal shows 256 colours and does not say more; the others named here show all.
        let program = environment["TERM_PROGRAM"] ?? ""
        if ["ghostty", "iTerm.app", "WezTerm", "vscode", "zed"].contains(program) { return .trueColor }
        if term.contains("kitty") || term.contains("ghostty") || term.contains("direct") { return .trueColor }
        return .indexed256
    }
}

extension Frame {
    /// The escape sequences that turn what `previous` put on the terminal into this frame.
    /// With no previous frame (or one of another size) everything is drawn.
    public func output(after previous: Frame?, depth: ColorDepth = .trueColor) -> String {
        var out = ""
        let previous = previous.flatMap { $0.width == width && $0.height == height ? $0 : nil }
        if previous == nil { out += "\u{1B}[0m\u{1B}[2J" }
        var current: Style?
        var pen: Point?
        for y in 0..<height {
            var x = 0
            while x < width {
                let cell = cells[y * width + x]
                if let previous, previous.cells[y * width + x] == cell {
                    x += 1
                    continue
                }
                // The right half of a wide character is drawn with its left half.
                if cell.text.isEmpty {
                    x += 1
                    continue
                }
                if pen != Point(x, y) { out += "\u{1B}[\(y + 1);\(x + 1)H" }
                if current != cell.style {
                    out += Self.sgr(cell.style, depth)
                    current = cell.style
                }
                out += cell.text
                let wide = x + 1 < width && cells[y * width + x + 1].text.isEmpty ? 2 : 1
                x += wide
                pen = Point(x, y)
            }
        }
        if current != nil { out += "\u{1B}[0m" }
        if let cursor, cursor.x >= 0, cursor.x < width, cursor.y >= 0, cursor.y < height {
            out += "\u{1B}[\(cursor.y + 1);\(cursor.x + 1)H\u{1B}[?25h"
        } else if previous == nil || previous?.cursor != nil {
            out += "\u{1B}[?25l"
        }
        return out
    }

    private static func sgr(_ style: Style, _ depth: ColorDepth) -> String {
        var codes = ["0"]
        if style.bold { codes.append("1") }
        if style.dim { codes.append("2") }
        if style.italic { codes.append("3") }
        if style.underline { codes.append("4") }
        if style.inverse { codes.append("7") }
        codes += color(style.foreground, base: 38, depth)
        codes += color(style.background, base: 48, depth)
        return "\u{1B}[" + codes.joined(separator: ";") + "m"
    }

    private static func color(_ color: Color, base: Int, _ depth: ColorDepth) -> [String] {
        guard case .rgb(let red, let green, let blue) = color else { return [] }
        switch depth {
        case .none: return []
        case .trueColor: return ["\(base)", "2", "\(red)", "\(green)", "\(blue)"]
        case .indexed256: return ["\(base)", "5", "\(indexed(red, green, blue))"]
        }
    }

    /// The nearest of the 256 colours: the 6×6×6 cube, or the grey ramp when that is closer.
    static func indexed(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Int {
        let levels = [0, 95, 135, 175, 215, 255]
        func nearest(_ value: UInt8) -> Int {
            levels.indices.min { abs(levels[$0] - Int(value)) < abs(levels[$1] - Int(value)) } ?? 0
        }
        let r = nearest(red), g = nearest(green), b = nearest(blue)
        func distance(_ a: (Int, Int, Int)) -> Int {
            let dr = a.0 - Int(red), dg = a.1 - Int(green), db = a.2 - Int(blue)
            return dr * dr + dg * dg + db * db
        }
        let cube = (levels[r], levels[g], levels[b])
        let average = (Int(red) + Int(green) + Int(blue)) / 3
        let step = min(max((average - 8 + 5) / 10, 0), 23)
        let grey = 8 + step * 10
        return distance((grey, grey, grey)) < distance(cube) ? 232 + step : 16 + 36 * r + 6 * g + b
    }
}
