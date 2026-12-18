import Foundation

public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = Modifiers(rawValue: 1)
    public static let alt = Modifiers(rawValue: 2)
    public static let control = Modifiers(rawValue: 4)
}

public enum Key: Equatable, Hashable, Sendable {
    case character(Character)
    case enter, tab, backspace, delete, escape, insert
    case up, down, left, right, home, end, pageUp, pageDown
    case function(Int)
}

public struct KeyPress: Equatable, Hashable, Sendable {
    public var key: Key
    public var modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// A plain character, as typing makes: no Control or Alt held.
    public var typed: Character? {
        guard case .character(let character) = key, modifiers.isDisjoint(with: [.control, .alt]) else { return nil }
        return character
    }

    public static func control(_ character: Character) -> KeyPress { KeyPress(.character(character), .control) }
    public static func alt(_ character: Character) -> KeyPress { KeyPress(.character(character), .alt) }
}

extension KeyPress: ExpressibleByUnicodeScalarLiteral, ExpressibleByExtendedGraphemeClusterLiteral {
    public init(extendedGraphemeClusterLiteral value: Character) { self.init(.character(value)) }
    public init(unicodeScalarLiteral value: Character) { self.init(.character(value)) }
}

public struct Mouse: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case press, release, drag, move, wheelUp, wheelDown }
    public enum Button: Equatable, Sendable { case left, middle, right, none }

    public var kind: Kind
    public var button: Button
    /// The cell under the pointer, counted from 0 at the top left.
    public var at: Point
    public var modifiers: Modifiers

    public init(_ kind: Kind, _ button: Button = .left, at: Point, modifiers: Modifiers = []) {
        self.kind = kind
        self.button = button
        self.at = at
        self.modifiers = modifiers
    }
}

/// Something that came from the terminal.
public enum Event: Equatable, Sendable {
    case key(KeyPress)
    case mouse(Mouse)
    /// Text pasted as one piece, line breaks and all.
    case paste(String)
    /// The window came to the front, or left it.
    case focus(Bool)
    /// The terminal's answer to "what is your background colour?".
    case background(red: Double, green: Double, blue: Double)
}

/// Turns the bytes a terminal sends into keys, mouse events and pastes.
///
/// Bytes arrive in pieces of any size. What cannot be understood yet is kept until more arrives.
/// An Escape on its own looks like the start of a longer sequence: call `flush()` when nothing
/// followed it for a moment.
public struct InputParser: Sendable {
    private var buffer: [UInt8] = []
    /// The text of a paste that has begun, until its end mark arrives.
    private var paste: [UInt8]?
    private static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E] // ESC [ 2 0 1 ~

    public init() {}

    /// True when an Escape (or the start of a sequence) is waiting for what follows it.
    public var isPending: Bool { !buffer.isEmpty && paste == nil }

    public mutating func feed(_ bytes: some Sequence<UInt8>) -> [Event] {
        buffer.append(contentsOf: bytes)
        var events: [Event] = []
        while true {
            if paste != nil {
                guard let event = takePaste() else { break }
                events.append(event)
                continue
            }
            guard !buffer.isEmpty else { break }
            guard let (event, used) = parse() else { break }
            buffer.removeFirst(used)
            if let event { events.append(event) }
        }
        return events
    }

    /// Nothing more came: what is waiting is taken for what it looks like. A lone Escape is the Escape key.
    public mutating func flush() -> [Event] {
        guard paste == nil, !buffer.isEmpty else { return [] }
        var events: [Event] = []
        if buffer == [0x1B] {
            events.append(.key(KeyPress(.escape)))
        } else if buffer.first == 0x1B, buffer.count == 2, buffer[1] == 0x5B || buffer[1] == 0x4F {
            // Alt with [ or O, which could have been the start of something longer.
            events.append(.key(KeyPress(.character(Character(UnicodeScalar(buffer[1]))), .alt)))
        }
        // Anything else is half of something that never finished: dropped.
        buffer = []
        return events
    }

    private mutating func takePaste() -> Event? {
        paste?.append(contentsOf: buffer)
        buffer = []
        guard var text = paste else { return nil }
        guard let end = Self.find(Self.pasteEnd, in: text) else { return nil }
        buffer = Array(text[(end + Self.pasteEnd.count)...])
        text.removeSubrange(end...)
        paste = nil
        // Terminals send a carriage return for each line break of a paste.
        let string = String(decoding: text, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return .paste(string)
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        for start in 0...(haystack.count - needle.count) where haystack[start] == needle[0] {
            if Array(haystack[start..<(start + needle.count)]) == needle { return start }
        }
        return nil
    }

    /// One event from the start of the buffer and how many bytes it took, or nil when more bytes are needed.
    /// An event of nil with bytes used is something understood and ignored.
    private mutating func parse() -> (Event?, Int)? {
        let first = buffer[0]
        switch first {
        case 0x1B:
            return escape()
        case 0x0D, 0x0A:
            return (.key(KeyPress(.enter)), 1)
        case 0x09:
            return (.key(KeyPress(.tab)), 1)
        case 0x7F, 0x08:
            return (.key(KeyPress(.backspace)), 1)
        case 0x00:
            return (.key(KeyPress(.character(" "), .control)), 1)
        case 0x01...0x1A:
            return (.key(KeyPress(.character(Character(UnicodeScalar(first + 0x60))), .control)), 1)
        case 0x1C...0x1F:
            // Control with \ ] ^ _
            return (.key(KeyPress(.character(Character(UnicodeScalar(first + 0x40))), .control)), 1)
        default:
            return character(at: 0).map { (.key(KeyPress(.character($0.0))), $0.1) } ?? (buffer.count < Self.length(first) ? nil : (nil, 1))
        }
    }

    private static func length(_ lead: UInt8) -> Int {
        lead < 0x80 ? 1 : lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
    }

    /// The character that starts at an offset, with the bytes it takes. Nil when it is incomplete or not text.
    private func character(at offset: Int) -> (Character, Int)? {
        let length = Self.length(buffer[offset])
        guard buffer.count >= offset + length else { return nil }
        let first = String(decoding: buffer[offset..<(offset + length)], as: UTF8.self)
        guard first.count == 1, first.utf8.count == length else { return nil }
        // As much more as belongs to the same character: accents, and the parts of an emoji, come
        // as code points of their own.
        var end = offset + length
        while end < buffer.count, end - offset < 64, buffer[end] >= 0xC0 {
            let next = Self.length(buffer[end])
            guard end + next <= buffer.count else { break }
            end += next
        }
        let text = String(decoding: buffer[offset..<end], as: UTF8.self)
        guard let character = text.first else { return nil }
        let used = String(character).utf8.count
        return used >= length && used <= end - offset ? (character, used) : (first.first!, length)
    }

    private mutating func escape() -> (Event?, Int)? {
        guard buffer.count > 1 else { return nil }
        switch buffer[1] {
        case 0x5B: // [
            return csi()
        case 0x4F: // O
            guard buffer.count > 2 else { return nil }
            let key: Key? = switch buffer[2] {
            case 0x41: .up
            case 0x42: .down
            case 0x43: .right
            case 0x44: .left
            case 0x48: .home
            case 0x46: .end
            case 0x50: .function(1)
            case 0x51: .function(2)
            case 0x52: .function(3)
            case 0x53: .function(4)
            default: nil
            }
            return (key.map { .key(KeyPress($0)) }, 3)
        case 0x5D: // ] : an answer from the terminal, ended by BEL or ESC \
            var index = 2
            while index < buffer.count {
                if buffer[index] == 0x07 { return (osc(Array(buffer[2..<index])), index + 1) }
                if buffer[index] == 0x1B {
                    guard index + 1 < buffer.count else { return nil }
                    if buffer[index + 1] == 0x5C { return (osc(Array(buffer[2..<index])), index + 2) }
                }
                index += 1
            }
            return nil
        case 0x1B:
            // Escape, then the start of something else.
            return (.key(KeyPress(.escape)), 1)
        case 0x0D, 0x0A:
            return (.key(KeyPress(.enter, .alt)), 2)
        case 0x7F, 0x08:
            return (.key(KeyPress(.backspace, .alt)), 2)
        case 0x01...0x1A:
            return (.key(KeyPress(.character(Character(UnicodeScalar(buffer[1] + 0x60))), [.alt, .control])), 2)
        default:
            // Alt with a character.
            guard let (character, length) = character(at: 1) else {
                return buffer.count < 1 + Self.length(buffer[1]) ? nil : (nil, 2)
            }
            return (.key(KeyPress(.character(character), .alt)), 1 + length)
        }
    }

    private func osc(_ body: [UInt8]) -> Event? {
        // "11;rgb:RRRR/GGGG/BBBB"
        let text = String(decoding: body, as: UTF8.self)
        guard text.hasPrefix("11;rgb:") else { return nil }
        let parts = text.dropFirst(7).split(separator: "/")
        guard parts.count == 3 else { return nil }
        let values = parts.compactMap { part -> Double? in
            guard let value = UInt64(part, radix: 16), !part.isEmpty else { return nil }
            return Double(value) / Double((1 << (4 * part.count)) - 1)
        }
        guard values.count == 3 else { return nil }
        return .background(red: values[0], green: values[1], blue: values[2])
    }

    private mutating func csi() -> (Event?, Int)? {
        // Parameter bytes, then intermediates, then one final byte.
        var index = 2
        while index < buffer.count, (0x20...0x3F).contains(buffer[index]) { index += 1 }
        guard index < buffer.count else { return nil }
        let final = buffer[index]
        let body = String(decoding: buffer[2..<index], as: UTF8.self)
        let used = index + 1
        guard (0x40...0x7E).contains(final) else { return (nil, used) }

        if body.hasPrefix("<"), final == 0x4D || final == 0x6D {
            return (mouse(body.dropFirst(), released: final == 0x6D), used)
        }
        if final == 0x4D, body.isEmpty {
            // The old mouse report: three more bytes. Not asked for, so only stepped over.
            return buffer.count >= used + 3 ? (nil, used + 3) : nil
        }
        // Answers to questions (device attributes, cursor position with "?") are not keys.
        guard !body.hasPrefix("?"), !body.hasPrefix(">"), !body.hasPrefix("=") else { return (nil, used) }
        let numbers = body.split(separator: ";", omittingEmptySubsequences: false).map { Int($0.split(separator: ":").first ?? "") }
        let modifiers = Self.modifiers(numbers.count > 1 ? numbers[1] : nil)

        func press(_ key: Key, _ extra: Modifiers = []) -> (Event?, Int) { (.key(KeyPress(key, modifiers.union(extra))), used) }
        switch final {
        case 0x41: return press(.up)
        case 0x42: return press(.down)
        case 0x43: return press(.right)
        case 0x44: return press(.left)
        case 0x48: return press(.home)
        case 0x46: return press(.end)
        case 0x50: return press(.function(1))
        case 0x51: return press(.function(2))
        case 0x53: return press(.function(4))
        case 0x5A: return press(.tab, .shift) // Z
        case 0x49: return (.focus(true), used) // I
        case 0x4F: return (.focus(false), used) // O
        case 0x7E: // ~
            guard let number = numbers.first ?? nil else { return (nil, used) }
            if number == 200 {
                paste = []
                return (nil, used)
            }
            if number == 27, numbers.count >= 3, let code = numbers[2] {
                // "Other keys with modifiers", as xterm sends them.
                return (Self.coded(code, modifiers).map { .key($0) }, used)
            }
            let key: Key? = switch number {
            case 1, 7: .home
            case 2: .insert
            case 3: .delete
            case 4, 8: .end
            case 5: .pageUp
            case 6: .pageDown
            case 11...15: .function(number - 10)
            case 17...21: .function(number - 11)
            case 23, 24: .function(number - 12)
            default: nil
            }
            return (key.map { .key(KeyPress($0, modifiers)) }, used)
        case 0x75: // u : a key by its code point
            guard let code = numbers.first ?? nil else { return (nil, used) }
            return (Self.coded(code, modifiers).map { .key($0) }, used)
        default:
            return (nil, used)
        }
    }

    /// The modifiers in a sequence's second parameter: one more than a set of bits.
    private static func modifiers(_ value: Int?) -> Modifiers {
        guard let value, value > 1 else { return [] }
        let bits = value - 1
        var result: Modifiers = []
        if bits & 1 != 0 { result.insert(.shift) }
        if bits & 2 != 0 { result.insert(.alt) }
        if bits & 4 != 0 { result.insert(.control) }
        return result
    }

    private static func coded(_ code: Int, _ modifiers: Modifiers) -> KeyPress? {
        switch code {
        case 13: return KeyPress(.enter, modifiers)
        case 9: return KeyPress(.tab, modifiers)
        case 27: return KeyPress(.escape, modifiers)
        case 127, 8: return KeyPress(.backspace, modifiers)
        default:
            guard let scalar = UnicodeScalar(code), code >= 32 else { return nil }
            // Shift is already in the character when one was sent for it.
            let character = Character(scalar)
            return KeyPress(.character(character), character.isLetter ? modifiers : modifiers.subtracting(.shift))
        }
    }

    private func mouse(_ body: Substring, released: Bool) -> Event? {
        let numbers = body.split(separator: ";").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        let code = numbers[0]
        let at = Point(numbers[1] - 1, numbers[2] - 1)
        var modifiers: Modifiers = []
        if code & 4 != 0 { modifiers.insert(.shift) }
        if code & 8 != 0 { modifiers.insert(.alt) }
        if code & 16 != 0 { modifiers.insert(.control) }
        if code & 64 != 0 {
            return .mouse(Mouse(code & 1 == 0 ? .wheelUp : .wheelDown, .none, at: at, modifiers: modifiers))
        }
        let button: Mouse.Button = switch code & 3 {
        case 0: .left
        case 1: .middle
        case 2: .right
        default: .none
        }
        let kind: Mouse.Kind = released ? .release : code & 32 != 0 ? (button == .none ? .move : .drag) : .press
        return .mouse(Mouse(kind, button, at: at, modifiers: modifiers))
    }
}
