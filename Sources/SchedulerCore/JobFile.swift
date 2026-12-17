import Foundation
import Yams

/// What is wrong with a job file, in words a person can act on.
public struct JobFileError: Error, Equatable, Sendable, CustomStringConvertible {
    /// 1-based line in the file, when the problem can be pinned to one.
    public var line: Int?
    public var message: String

    public init(line: Int?, message: String) {
        self.line = line
        self.message = message
    }

    public var description: String {
        guard let line else { return message }
        return "Line \(line): \(message)"
    }
}

/// Reads and writes the YAML for one job.
///
///     name: Renew certificates
///     run: ~/scripts/renew-certs.sh
///     at: "09:30"        # or  every: 15m
///     days: [mon]        # optional, with "at"
///     enabled: false     # optional, default true
public enum JobFile {
    public static let knownKeys = ["name", "run", "every", "at", "days", "enabled"]

    // MARK: Reading

    public static func decode(_ text: String, id: String) throws -> Job {
        let root: Node?
        do {
            root = try Yams.compose(yaml: text)
        } catch let error as YamlError {
            throw JobFileError(yaml: error)
        } catch {
            throw JobFileError(line: nil, message: "The file is not valid YAML.")
        }
        guard let root else {
            throw JobFileError(line: nil, message: "The file is empty.")
        }
        guard case .mapping(let mapping) = root else {
            throw JobFileError(line: root.mark?.line, message: "Expected settings such as “name: …”, one per line.")
        }

        var values: [String: Node] = [:]
        var keyLines: [String: Int] = [:]
        for (keyNode, valueNode) in mapping {
            guard let key = keyNode.scalar?.string else {
                throw JobFileError(line: keyNode.mark?.line, message: "Setting names must be plain words.")
            }
            guard knownKeys.contains(key) else {
                let hint = closestKey(to: key).map { " Did you mean “\($0)”?" } ?? ""
                throw JobFileError(line: keyNode.mark?.line, message: "Unknown key “\(key)”.\(hint)")
            }
            guard values[key] == nil else {
                throw JobFileError(line: keyNode.mark?.line, message: "“\(key)” appears more than once.")
            }
            values[key] = valueNode
            keyLines[key] = keyNode.mark?.line
        }

        func value(_ key: String) throws -> String? {
            guard let node = values[key] else { return nil }
            guard let scalar = node.scalar else {
                throw JobFileError(line: keyLines[key], message: "“\(key)” should be a single value.")
            }
            // An empty value ("name:") arrives as an empty or null scalar.
            return node.null != nil && scalar.style == .plain ? "" : scalar.string
        }

        guard let name = try value("name")?.trimmingCharacters(in: .whitespaces) else {
            throw JobFileError(line: nil, message: "Missing “name”.")
        }
        guard !name.isEmpty else {
            throw JobFileError(line: keyLines["name"], message: "“name” has no value.")
        }
        guard let run = try value("run") else {
            throw JobFileError(line: nil, message: "Missing “run”: the script to run.")
        }

        let schedule: Schedule
        switch (try value("every"), try value("at")) {
        case (.some, .some):
            let line = max(keyLines["every"] ?? 0, keyLines["at"] ?? 0)
            throw JobFileError(line: line == 0 ? nil : line, message: "Use either “every” or “at”, not both.")
        case (nil, nil):
            throw JobFileError(line: nil, message: "Missing a schedule: add “every: 15m” or “at: \"09:30\"”.")
        case (.some(let every), nil):
            guard values["days"] == nil else {
                throw JobFileError(line: keyLines["days"], message: "“days” only works together with “at”.")
            }
            guard let minutes = minutes(from: every) else {
                throw JobFileError(line: keyLines["every"], message: "“every” should look like 15m or 2h.")
            }
            guard minutes >= 1 else {
                throw JobFileError(line: keyLines["every"], message: "“every” must be at least 1 minute.")
            }
            schedule = .every(minutes: minutes)
        case (nil, .some(let at)):
            guard let time = TimeOfDay(string: at.trimmingCharacters(in: .whitespaces)) else {
                throw JobFileError(line: keyLines["at"], message: "“at” should be a 24-hour time such as \"09:30\".")
            }
            schedule = .at(time, days: try days(from: values["days"], line: keyLines["days"]))
        }

        var enabled = true
        if let raw = try value("enabled") {
            switch raw.lowercased() {
            case "true", "yes", "on": enabled = true
            case "false", "no", "off": enabled = false
            default:
                throw JobFileError(line: keyLines["enabled"], message: "“enabled” should be true or false.")
            }
        }

        return Job(id: id, name: name, run: run.trimmingCharacters(in: .whitespaces), schedule: schedule, enabled: enabled)
    }

    /// "15m", "2h", "15 min" or a bare number of minutes.
    static func minutes(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let match = trimmed.wholeMatch(of: /(\d{1,6})\s*(m|min|mins|minutes|h|hr|hours)?/) else { return nil }
        guard let number = Int(match.1) else { return nil }
        let unit = match.2.map(String.init) ?? "m"
        return unit.hasPrefix("h") ? number * 60 : number
    }

    private static func days(from node: Node?, line: Int?) throws -> Set<Weekday> {
        guard let node else { return [] }
        let items: [Node]
        switch node {
        case .sequence(let sequence): items = Array(sequence)
        case .scalar: items = [node]
        default: throw JobFileError(line: line, message: "“days” should be a list such as [mon, wed].")
        }
        var days: Set<Weekday> = []
        for item in items {
            let raw = item.scalar?.string.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard let day = Weekday(rawValue: String(raw.prefix(3))), raw.count == 3 || fullDayNames[day] == raw else {
                throw JobFileError(
                    line: item.mark?.line ?? line,
                    message: "Unknown day “\(raw)”. Use mon, tue, wed, thu, fri, sat or sun."
                )
            }
            days.insert(day)
        }
        return days
    }

    private static let fullDayNames: [Weekday: String] = [
        .mon: "monday", .tue: "tuesday", .wed: "wednesday", .thu: "thursday",
        .fri: "friday", .sat: "saturday", .sun: "sunday",
    ]

    /// The known key nearest to a mistyped one, if it is close enough to suggest.
    static func closestKey(to key: String) -> String? {
        let scored = knownKeys.map { ($0, editDistance(key.lowercased(), $0)) }
        guard let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= 2 else { return nil }
        return best.0
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, cb) in b.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (ca == cb ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    // MARK: Writing

    /// The file text for a job: fixed key order, times always quoted.
    public static func encode(_ job: Job) -> String {
        var lines = ["name: \(scalar(job.name))", "run: \(scalar(job.run))"]
        switch job.schedule {
        case .every(let minutes):
            lines.append("every: \(max(1, minutes))m")
        case .at(let time, let days):
            lines.append("at: \"\(time.string)\"")
            if !days.isEmpty {
                lines.append("days: [\(days.sorted().map(\.rawValue).joined(separator: ", "))]")
            }
        }
        if !job.enabled { lines.append("enabled: false") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes a string as a YAML value, quoting it unless it is obviously safe bare.
    static func scalar(_ value: String) -> String {
        let reserved: Set<String> = ["", "true", "false", "yes", "no", "on", "off", "null", "~"]
        let bare = value.wholeMatch(of: /[A-Za-z0-9_~\/.][A-Za-z0-9_~\/. ()+@%=-]*/) != nil
        if bare, !value.hasSuffix(" "), !reserved.contains(value.lowercased()), Double(value) == nil {
            return value
        }
        var out = "\""
        for unit in value.unicodeScalars {
            switch unit {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if unit.value < 0x20 {
                    out += String(format: "\\x%02X", unit.value)
                } else {
                    out.unicodeScalars.append(unit)
                }
            }
        }
        return out + "\""
    }
}

extension JobFileError {
    init(yaml error: YamlError) {
        switch error {
        case let .scanner(_, problem, mark, _), let .parser(_, problem, mark, _), let .composer(_, problem, mark, _):
            self.init(line: mark.line, message: "Not valid YAML: \(problem).")
        case let .duplicatedKeysInMapping(duplicates, context):
            let key = duplicates.first ?? "A key"
            self.init(line: context.mark.line, message: "“\(key)” appears more than once.")
        default:
            self.init(line: nil, message: "The file is not valid YAML.")
        }
    }
}
