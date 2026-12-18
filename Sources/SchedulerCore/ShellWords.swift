import Foundation

/// Arguments written on one line the way a shell takes them: split at spaces, with quotes around
/// an argument that has spaces in it. Only the splitting is shell-like; nothing is expanded.
public enum ShellWords {
    /// `--to "Jane Doe" -v` becomes ["--to", "Jane Doe", "-v"]. Single quotes keep everything as it
    /// is, double quotes and a backslash outside quotes let `\` keep the next character. Returns nil
    /// when a quote is left open.
    public static func split(_ line: String) -> [String]? {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            switch quote {
            case "'":
                if character == "'" { quote = nil } else { current.append(character) }
            case "\"":
                if character == "\"" { quote = nil } else if character == "\\" { escaped = true } else { current.append(character) }
            default:
                if character == " " || character == "\t" || character.isNewline {
                    if inWord { words.append(current) }
                    current = ""
                    inWord = false
                } else {
                    inWord = true
                    if character == "'" || character == "\"" {
                        quote = character
                    } else if character == "\\" {
                        escaped = true
                    } else {
                        current.append(character)
                    }
                }
            }
        }
        guard quote == nil, !escaped else { return nil }
        if inWord { words.append(current) }
        return words
    }

    /// The other way: one line that `split` reads back as the same arguments.
    public static func join(_ words: [String]) -> String {
        words.map(quote).joined(separator: " ")
    }

    static func quote(_ word: String) -> String {
        let plain = word.wholeMatch(of: /[A-Za-z0-9_@%+=:,.\/~-]+/) != nil
        if plain { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
