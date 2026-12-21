import AppKit
import SchedulerCore

extension NSAttributedString.Key {
    static let tableLine = NSAttributedString.Key("SchedulerTableLine")
}

@MainActor
final class TerminalRenderer {
    typealias Line = TerminalOutput.Line
    typealias Row = PipeTable.Row
    private var parser = TerminalOutput()
    private var header: Line?
    private var rows = [Row]()
    // Bound padding when a single very wide value is followed by many short rows.
    private var columnLengths = [Int]()
    private var aligns = [PipeTable.Alignment]()
    private(set) var stable = 0
    private(set) var width: CGFloat = 0
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var unit: CGFloat { (" " as NSString).size(withAttributes: [.font: font]).width }

    static func color(_ index: Int) -> NSColor {
        let palette = [0x55555A,0xFF6961,0x62CE75,0xE2BC58,0x669DFF,0xCA83EF,0x53C8D4,0xDDDDDF,
                       0x929298,0xFF958F,0x91EF99,0xFFDB78,0x98BFFF,0xE4ABFF,0x89EBF2,0xFFFFFF]
        let rgb: Int
        switch index {
        case 0..<16: rgb = palette[index]
        case 16..<232:
            let n = index - 16, steps = [0,95,135,175,215,255]
            rgb = steps[n/36] * 65536 + steps[n/6%6] * 256 + steps[n%6]
        case 232..<256: rgb = (8 + 10 * (index - 232)) * 65793
        default: rgb = index - 256
        }
        return NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat(rgb >> 8 & 255)/255,
                       blue: CGFloat(rgb & 255)/255, alpha: 1)
    }

    func styled(_ line: Line, heading: Bool = false) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        var start = 0
        while start < line.count {
            let s = line[start].style
            var end = start + 1
            while end < line.count && line[end].style == s { end += 1 }
            var fg = s.fg.map(Self.color) ?? Theme.nsColor(0xF5F5F7, 0xF5F5F7)
            var bg = s.bg.map(Self.color)
            if s.inverse { (fg, bg) = (bg ?? .black, fg) }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: heading || s.bold ? NSFont.monospacedSystemFont(ofSize: 12, weight: .bold) : font,
                .foregroundColor: s.dim ? fg.withAlphaComponent(0.6) : fg
            ]
            attrs[.backgroundColor] = bg
            if s.italic { attrs[.obliqueness] = 0.18 }
            if s.underline { attrs[.underlineStyle] = 1 }
            if s.strike { attrs[.strikethroughStyle] = 1 }
            result.append(NSAttributedString(string: String(line[start..<end].map(\.character)), attributes: attrs))
            start = end
        }
        return result
    }

    // Keep the candidate header and open table editable until the next ordinary line.
    func append(_ input: String, finished: Bool, to storage: NSTextStorage) {
        var stream = parser
        stream.feed(input) { consume($0, storage) }
        parser = stream
        if finished && !stream.line.isEmpty { consume(stream.line, storage) }
        stable = storage.length
        flush(storage)
        if !finished { storage.append(styled(stream.line)) }
    }

    private func consume(_ line: Line, _ storage: NSTextStorage) {
        let row = line.count <= 8192 ? PipeTable.row(line) : nil
        if let row, !rows.isEmpty, row.count == aligns.count {
            let lengths = zip(columnLengths, row).map { max($0, $1.count) }
            if (lengths.reduce(0, +) + 3 * row.count) * (rows.count + 1) <= 1_000_000 {
                columnLengths = lengths
                rows.append(row)
                return
            }
        }
        if let row, let header, let first = PipeTable.row(header), first.count == row.count,
           let alignment = PipeTable.alignment(row) {
            self.header = nil
            rows = [first]
            columnLengths = first.map(\.count)
            aligns = alignment
            return
        }
        flush(storage)
        rows.removeAll()
        header = row == nil ? nil : line
        if row == nil {
            storage.append(styled(line))
            storage.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        }
    }

    private func flush(_ storage: NSTextStorage) {
        if let header { storage.append(styled(header + [.init("\n")])) }
        guard !rows.isEmpty else { return }
        let start = storage.length
        let cells = rows.enumerated().map { i, row in row.map { styled($0, heading: i == 0) } }
        let step = unit
        let widths = aligns.indices.map { j in
            max(1, Int(ceil((cells.map { $0[j].size().width }.max() ?? 0) / step - 0.001)))
        }
        func put(_ text: String) {
            storage.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.lightGray]))
        }
        func border(_ left: String, _ join: String, _ right: String) {
            put(left + widths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: join) + right + "\n")
        }
        width = max(width, CGFloat(widths.reduce(1) { $0 + $1 + 3 }) * step + 12)
        border("┌","┬","┐")
        for (i, row) in cells.enumerated() {
            if i == 1 { border("├","┼","┤") }
            put("│")
            for (j, cell) in row.enumerated() {
                let gap = CGFloat(widths[j]) * step - cell.size().width
                let count = max(0, Int((gap / step).rounded()))
                let left = aligns[j] == .right ? count : aligns[j] == .center ? count / 2 : 0
                put(String(repeating: " ", count: left + 1))
                storage.append(cell)
                put(String(repeating: " ", count: count - left + 1))
                storage.addAttribute(.kern, value: gap - CGFloat(count) * step, range: NSRange(location: storage.length - 1, length: 1))
                put("│")
            }
            put("\n")
        }
        border("└","┴","┘")
        storage.addAttribute(.tableLine, value: true, range: NSRange(location: start, length: storage.length - start))
    }
}
