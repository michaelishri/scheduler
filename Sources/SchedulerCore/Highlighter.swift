import Foundation

/// The languages the editor colours.
public enum ScriptLanguage: String, Sendable, CaseIterable {
    case shell, python, ruby, javascript, plain

    /// Picks the language from the "#!" line, then from the file extension.
    public static func detect(text: String, fileName: String) -> ScriptLanguage {
        let firstLine = text.prefix(200).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if firstLine.hasPrefix("#!"), let byInterpreter = language(forInterpreter: interpreter(in: firstLine)) {
            return byInterpreter
        }
        switch (fileName as NSString).pathExtension.lowercased() {
        case "sh", "bash", "zsh", "ksh", "command", "bashrc", "zshrc", "profile": return .shell
        case "py", "pyw": return .python
        case "rb": return .ruby
        case "js", "mjs", "cjs", "ts": return .javascript
        default: return .plain
        }
    }

    /// The program named on a "#!" line: "bash" for both "#!/bin/bash" and "#!/usr/bin/env bash -e".
    static func interpreter(in shebang: String) -> String {
        var words = shebang.dropFirst(2).split(separator: " ", omittingEmptySubsequences: true).map { ($0 as Substring).split(separator: "/").last.map(String.init) ?? "" }
        if words.first == "env" {
            words.removeFirst()
            words.removeAll { $0.hasPrefix("-") }
        }
        return words.first ?? ""
    }

    private static func language(forInterpreter name: String) -> ScriptLanguage? {
        if ["sh", "bash", "zsh", "ksh", "dash", "ash"].contains(name) { return .shell }
        if name.hasPrefix("python") { return .python }
        if name.hasPrefix("ruby") { return .ruby }
        if ["node", "nodejs", "deno", "bun"].contains(name) { return .javascript }
        return nil
    }

    /// The name shown above the editor: "Bash", "Python", "Plain text".
    public static func displayName(text: String, fileName: String) -> String {
        let language = detect(text: text, fileName: fileName)
        switch language {
        case .shell:
            let firstLine = text.prefix(200).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let name = firstLine.hasPrefix("#!") ? interpreter(in: firstLine) : (fileName as NSString).pathExtension.lowercased()
            switch name {
            case "bash": return "Bash"
            case "zsh": return "Zsh"
            default: return "Shell"
            }
        case .python: return "Python"
        case .ruby: return "Ruby"
        case .javascript: return "JavaScript"
        case .plain: return "Plain text"
        }
    }
}

/// A small tokenizer: enough to colour comments, strings, keywords, numbers and variables.
public enum Highlighter {
    public enum Kind: Sendable, Equatable {
        case comment, string, keyword, number, variable
    }

    public struct Token: Equatable, Sendable {
        /// In UTF-16 units, as text views count.
        public let range: NSRange
        public let kind: Kind
    }

    private static let keywords: [ScriptLanguage: Set<String>] = [
        .shell: [
            "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function",
            "select", "time", "return", "exit", "break", "continue", "local", "export", "readonly", "declare", "typeset",
            "unset", "set", "shift", "source", "trap", "exec", "eval",
            // Built-in commands, coloured with the keywords as the design does.
            "echo", "printf", "read", "cd", "test",
        ],
        .python: [
            "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del",
            "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "nonlocal",
            "not", "or", "pass", "raise", "return", "try", "while", "with", "yield", "match", "case",
        ],
        .ruby: [
            "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do", "else", "elsif", "end", "ensure",
            "false", "for", "if", "in", "module", "next", "nil", "not", "or", "redo", "rescue", "retry", "return", "self",
            "super", "then", "true", "undef", "unless", "until", "when", "while", "yield", "require", "require_relative",
        ],
        .javascript: [
            "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do",
            "else", "export", "extends", "false", "finally", "for", "from", "function", "if", "import", "in", "instanceof",
            "let", "new", "null", "of", "return", "static", "super", "switch", "this", "throw", "true", "try", "typeof",
            "undefined", "var", "void", "while", "with", "yield",
        ],
    ]

    public static func tokens(in text: String, language: ScriptLanguage) -> [Token] {
        guard language != .plain else { return [] }
        var scanner = Scanner(units: Array(text.utf16), language: language, keywords: keywords[language] ?? [])
        scanner.run()
        return scanner.tokens
    }

    private struct Scanner {
        let units: [UInt16]
        let language: ScriptLanguage
        let keywords: Set<String>
        var tokens: [Token] = []
        var index = 0

        private func unit(_ offset: Int) -> UInt16? {
            let position = index + offset
            return position >= 0 && position < units.count ? units[position] : nil
        }

        private static func isWordStart(_ u: UInt16) -> Bool {
            (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95
        }

        private static func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }

        private static func isWord(_ u: UInt16) -> Bool { isWordStart(u) || isDigit(u) }

        private static func isSpace(_ u: UInt16) -> Bool { u == 32 || u == 9 || u == 10 || u == 13 }

        private mutating func add(_ kind: Kind, from start: Int) {
            if index > start { tokens.append(Token(range: NSRange(location: start, length: index - start), kind: kind)) }
        }

        private mutating func skipToLineEnd() {
            while index < units.count, units[index] != 10 { index += 1 }
        }

        mutating func run() {
            while index < units.count {
                let u = units[index]
                let start = index
                switch u {
                case 35 where language != .javascript: // #
                    // In a shell "#" starts a comment only at the start of a word: not in "$#" or "${#list}".
                    let previous = unit(-1)
                    if language == .shell, let previous, !(Self.isSpace(previous) || previous == 59 || previous == 40 || previous == 41 || previous == 38 || previous == 124) {
                        index += 1
                    } else {
                        skipToLineEnd()
                        add(.comment, from: start)
                    }
                case 47 where language == .javascript && unit(1) == 47: // //
                    skipToLineEnd()
                    add(.comment, from: start)
                case 47 where language == .javascript && unit(1) == 42: // /*
                    index += 2
                    while index < units.count, !(units[index] == 42 && unit(1) == 47) { index += 1 }
                    index = min(index + 2, units.count)
                    add(.comment, from: start)
                case 34, 39: // " '
                    string(quote: u)
                case 96 where language == .javascript: // `
                    string(quote: u)
                case 36 where language == .shell: // $
                    variable()
                case 36 where language == .ruby && unit(1).map(Self.isWordStart) == true, 64 where language == .ruby && unit(1).map({ Self.isWordStart($0) || $0 == 64 }) == true:
                    index += 1
                    while index < units.count, Self.isWord(units[index]) || units[index] == 64 { index += 1 }
                    add(.variable, from: start)
                default:
                    if Self.isDigit(u) {
                        while index < units.count, Self.isWord(units[index]) || units[index] == 46 { index += 1 }
                        add(.number, from: start)
                    } else if Self.isWordStart(u) {
                        while index < units.count, Self.isWord(units[index]) { index += 1 }
                        if language == .ruby, index < units.count, units[index] == 63 { index += 1 }
                        word(from: start)
                    } else {
                        index += 1
                    }
                }
            }
        }

        private mutating func word(from start: Int) {
            guard keywords.contains(String(decoding: units[start..<index], as: UTF16.self)) else { return }
            if language == .shell {
                // "for" is a keyword; "--for", "a.for" and "for=1" are not.
                if start > 0 {
                    let previous = units[start - 1]
                    if previous == 45 || previous == 46 || previous == 47 || previous == 36 || Self.isWord(previous) { return }
                }
                if index < units.count {
                    let next = units[index]
                    if next == 61 || next == 45 || next == 46 || next == 47 { return }
                }
            }
            tokens.append(Token(range: NSRange(location: start, length: index - start), kind: .keyword))
        }

        /// A "$name", "${…}", "$(…" opener or special parameter such as "$?" and "$1".
        private mutating func variable() {
            let start = index
            index += 1
            guard index < units.count else { return }
            let next = units[index]
            if next == 123 { // {
                while index < units.count, units[index] != 125, units[index] != 10 { index += 1 }
                if index < units.count, units[index] == 125 { index += 1 }
                add(.variable, from: start)
            } else if Self.isWordStart(next) {
                while index < units.count, Self.isWord(units[index]) { index += 1 }
                add(.variable, from: start)
            } else if Self.isDigit(next) || [63, 35, 64, 42, 33, 36, 45].contains(next) { // ? # @ * ! $ -
                index += 1
                add(.variable, from: start)
            }
        }

        private mutating func string(quote: UInt16) {
            let start = index
            let triple = language == .python && unit(1) == quote && unit(2) == quote
            // Shell strings, Python triple quotes and JavaScript templates may run over several lines.
            let multiline = triple || language == .shell || quote == 96
            let escapes = !(language == .shell && quote == 39)
            let interpolates = (language == .shell && quote == 34) || quote == 96
            index += triple ? 3 : 1
            var pieceStart = start
            while index < units.count {
                let u = units[index]
                if escapes, u == 92 { // backslash
                    index = min(index + 2, units.count)
                } else if u == quote {
                    if !triple {
                        index += 1
                        break
                    }
                    if unit(1) == quote, unit(2) == quote {
                        index += 3
                        break
                    }
                    index += 1
                } else if u == 10, !multiline {
                    break
                } else if interpolates, u == 36, language == .shell || unit(1) == 123 {
                    // A variable inside the string: close the string piece, colour the variable, carry on.
                    add(.string, from: pieceStart)
                    let before = index
                    let count = tokens.count
                    variable()
                    // A lone "$" produced no variable: it stays part of the string.
                    pieceStart = tokens.count > count ? index : before
                } else {
                    index += 1
                }
            }
            add(.string, from: pieceStart)
        }
    }
}
