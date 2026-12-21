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

/// A group of jobs kept together in one file, in the order they run when the group is run.
public struct JobGroup: Equatable, Sendable, Identifiable {
    /// The group file's name without ".yaml".
    public var id: String
    public var name: String
    public var description: String = ""
    /// The jobs in run order. Each id is "<group id>/<the job's id in the file>".
    public var jobs: [Job]

    public init(id: String, name: String, description: String = "", jobs: [Job] = []) {
        self.id = id
        self.name = name
        self.description = description
        self.jobs = jobs
    }
}

/// What one file in the jobs folder holds: a job on its own, or a group of jobs.
public enum JobDocument: Equatable, Sendable {
    case job(Job)
    case group(JobGroup)
}

/// Reads and writes the YAML files in the jobs folder.
///
/// A job on its own:
///
///     name: Renew certificates
///     run: ~/scripts/renew-certs.sh
///     args: [--all, "Jane Doe"]   # optional, passed to the script as they are
///     at: "09:30"        # or  every: 15m. With neither, the job only runs when started.
///     days: [mon]        # optional, with "at"
///     enabled: false     # optional, default true
///
/// A group, with its jobs in run order:
///
///     name: Nightly backup
///     jobs:
///       - name: Dump databases
///         run: ~/scripts/dump-databases.sh
///         at: "01:30"
///       - name: Sync to NAS
///         run: ~/scripts/sync-to-nas.sh
///
/// A job in a group may carry `id: …`, which ties its run history to it. Without one, the id is made
/// from the name, so the app only writes `id` where the name alone would give a different one.
public enum JobFile {
    public static let knownKeys = ["name", "description", "run", "args", "start_triggers", "every", "at", "days", "enabled"]
    static let groupKeys = ["name", "description", "jobs"]
    static let groupJobKeys = ["id"] + knownKeys

    // MARK: Reading

    /// Reads a file that holds one job.
    public static func decode(_ text: String, id: String) throws -> Job {
        try job(from: try root(text), id: id, keys: knownKeys, line: nil).job
    }

    /// Reads a file that holds either one job or a group: a group is a file with a `jobs` list.
    public static func decodeDocument(_ text: String, id: String) throws -> JobDocument {
        let mapping = try root(text)
        if mapping.contains(where: { $0.key.scalar?.string == "jobs" }) {
            return .group(try group(from: mapping, id: id))
        }
        return .job(try job(from: mapping, id: id, keys: knownKeys, line: nil).job)
    }

    /// A guess for a file too broken to read: does it look as if it was meant to be a group?
    public static func looksLikeGroup(_ text: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: true).contains { $0.hasPrefix("jobs:") }
    }

    private static func root(_ text: String) throws -> Node.Mapping {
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
        return mapping
    }

    /// The settings of a mapping, checked against the keys allowed there.
    private struct Fields {
        var values: [String: Node] = [:]
        var lines: [String: Int] = [:]

        init(_ mapping: Node.Mapping, keys: [String]) throws {
            for (keyNode, valueNode) in mapping {
                guard let key = keyNode.scalar?.string else {
                    throw JobFileError(line: keyNode.mark?.line, message: "Setting names must be plain words.")
                }
                guard keys.contains(key) else {
                    let hint = JobFile.closestKey(to: key, among: keys).map { " Did you mean “\($0)”?" } ?? ""
                    throw JobFileError(line: keyNode.mark?.line, message: "Unknown key “\(key)”.\(hint)")
                }
                guard values[key] == nil else {
                    throw JobFileError(line: keyNode.mark?.line, message: "“\(key)” appears more than once.")
                }
                values[key] = valueNode
                lines[key] = keyNode.mark?.line
            }
        }

        func value(_ key: String) throws -> String? {
            guard let node = values[key] else { return nil }
            guard let scalar = node.scalar else {
                throw JobFileError(line: lines[key], message: "“\(key)” should be a single value.")
            }
            // An empty value ("name:") arrives as an empty or null scalar.
            return node.null != nil && scalar.style == .plain ? "" : scalar.string
        }
    }

    /// Reads one job's settings. `line` is where the job starts, for problems that have no line of their own.
    private static func job(from mapping: Node.Mapping, id: String, keys: [String], line: Int?) throws -> (job: Job, ownID: String?) {
        let fields = try Fields(mapping, keys: keys)
        let values = fields.values, keyLines = fields.lines

        guard let name = try fields.value("name")?.trimmingCharacters(in: .whitespaces) else {
            throw JobFileError(line: line, message: "Missing “name”.")
        }
        guard !name.isEmpty else {
            throw JobFileError(line: keyLines["name"], message: "“name” has no value.")
        }
        guard let run = try fields.value("run") else {
            throw JobFileError(line: line, message: "Missing “run”: the script to run.")
        }

        let schedule = try triggers(fields)

        var enabled = true
        if let raw = try fields.value("enabled") {
            switch raw.lowercased() {
            case "true", "yes", "on": enabled = true
            case "false", "no", "off": enabled = false
            default:
                throw JobFileError(line: keyLines["enabled"], message: "“enabled” should be true or false.")
            }
        }

        let arguments = try self.arguments(from: values["args"], line: keyLines["args"])

        var ownID: String?
        if let raw = try fields.value("id") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard trimmed.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9._-]*/) != nil else {
                throw JobFileError(line: keyLines["id"], message: "“id” should be a short word such as dump-databases: letters, digits, “-”, “_” and “.” only.")
            }
            ownID = trimmed
        }

        let job = Job(
            id: id, name: name, description: try fields.value("description") ?? "", run: run.trimmingCharacters(in: .whitespaces), arguments: arguments,
            schedule: schedule, enabled: enabled
        )
        return (job, ownID)
    }

    private static func clock(_ fields: Fields) throws -> Schedule {
        let values = fields.values, keyLines = fields.lines
        let schedule: Schedule
        switch (try fields.value("every"), try fields.value("at")) {
        case (.some, .some):
            let both = max(keyLines["every"] ?? 0, keyLines["at"] ?? 0)
            throw JobFileError(line: both == 0 ? nil : both, message: "Use either “every” or “at”, not both.")
        case (nil, nil):
            // No schedule: a job that only runs when it is started.
            guard values["days"] == nil else {
                throw JobFileError(line: keyLines["days"], message: "“days” only works together with “at”.")
            }
            schedule = .manual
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

        return schedule
    }

    private static func triggers(_ fields: Fields) throws -> Schedule {
        guard let list = fields.values["start_triggers"] else { return try clock(fields) }
        let line = fields.lines["start_triggers"]
        if ["at", "every", "days"].contains(where: { fields.values[$0] != nil }) {
            throw JobFileError(line: line, message: "Move at, days and every inside start_triggers.")
        }
        guard case .sequence(let items) = list else {
            throw JobFileError(line: line, message: "start_triggers must be a list.")
        }
        var result: [StartTrigger] = []
        for item in items {
            let problem = JobFileError(line: item.mark?.line ?? line, message: "Choose one of every, at or after_success.")
            guard case .mapping(let mapping) = item else { throw problem }
            let row = try Fields(mapping, keys: ["every", "at", "days", "after_success"])
            let trigger: StartTrigger
            if let id = try row.value("after_success") {
                guard row.values.count == 1, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw problem }
                trigger = .afterSuccess(jobID: id)
            } else {
                guard let value = try clock(row).startTriggers.first else { throw problem }
                trigger = value
            }
            guard !result.contains(trigger.normalized) else {
                throw JobFileError(line: item.mark?.line, message: "Duplicate start trigger.")
            }
            result.append(trigger.normalized)
        }
        return .triggers(result)
    }

    private static func group(from mapping: Node.Mapping, id: String) throws -> JobGroup {
        let fields = try Fields(mapping, keys: groupKeys)
        guard let name = try fields.value("name")?.trimmingCharacters(in: .whitespaces) else {
            throw JobFileError(line: nil, message: "Missing “name”: the group’s name.")
        }
        guard !name.isEmpty else {
            throw JobFileError(line: fields.lines["name"], message: "“name” has no value.")
        }

        let items: [Node]
        switch fields.values["jobs"] {
        case .sequence(let sequence)?: items = Array(sequence)
        // "jobs:" with nothing after it is a group with no jobs yet.
        case let node? where node.null != nil: items = []
        default:
            throw JobFileError(line: fields.lines["jobs"], message: "“jobs” should be a list, each job starting with “- name: …”.")
        }

        var parsed: [(job: Job, ownID: String?, line: Int?)] = []
        var taken: Set<String> = []
        for item in items {
            guard case .mapping(let jobMapping) = item else {
                throw JobFileError(line: item.mark?.line, message: "Each job should start with “- name: …”.")
            }
            let (job, ownID) = try job(from: jobMapping, id: "", keys: groupJobKeys, line: item.mark?.line)
            if let ownID, !taken.insert(ownID).inserted {
                throw JobFileError(line: item.mark?.line, message: "Two jobs have the id “\(ownID)”.")
            }
            parsed.append((job, ownID, item.mark?.line))
        }
        // A job with no id of its own gets one from its name, in file order.
        var jobs: [Job] = []
        for item in parsed {
            var job = item.job
            let local = item.ownID ?? free(slug(job.name), taken: &taken)
            job.id = Job.id(group: id, local: local)
            jobs.append(job)
        }
        return JobGroup(id: id, name: name, description: try fields.value("description") ?? "", jobs: jobs)
    }

    /// `base`, or `base-2`, `base-3`… if that is taken. The result is added to `taken`.
    static func free(_ base: String, taken: inout Set<String>) -> String {
        var candidate = base
        var counter = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        taken.insert(candidate)
        return candidate
    }

    /// "Renew certificates" becomes "renew-certificates".
    public static func slug(_ name: String, fallback: String = "job") -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let pieces = folded.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        let slug = pieces.joined(separator: "-")
        return slug.isEmpty ? fallback : String(slug.prefix(60))
    }

    /// "15m", "2h", "15 min" or a bare number of minutes.
    static func minutes(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let match = trimmed.wholeMatch(of: /(\d{1,6})\s*(m|min|mins|minutes|h|hr|hours)?/) else { return nil }
        guard let number = Int(match.1) else { return nil }
        let unit = match.2.map(String.init) ?? "m"
        return unit.hasPrefix("h") ? number * 60 : number
    }

    private static func arguments(from node: Node?, line: Int?) throws -> [String] {
        guard let node else { return [] }
        if node.null != nil, node.scalar?.style == .plain { return [] }
        guard case .sequence(let sequence) = node else {
            throw JobFileError(line: line, message: "“args” should be a list such as [--verbose, \"two words\"].")
        }
        return try sequence.map { item in
            guard let scalar = item.scalar else {
                throw JobFileError(line: item.mark?.line ?? line, message: "Each of the “args” should be a single value.")
            }
            return scalar.string
        }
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
    static func closestKey(to key: String, among keys: [String] = knownKeys) -> String? {
        let scored = keys.map { ($0, editDistance(key.lowercased(), $0)) }
        // Close, and not so short that two changes would turn it into any other word.
        guard let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= 2, best.1 < min(key.count, best.0.count) else { return nil }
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

    /// The file text for a job on its own: fixed key order, times always quoted.
    public static func encode(_ job: Job) -> String {
        lines(for: job, ownID: nil).joined(separator: "\n") + "\n"
    }

    public static func encode(_ document: JobDocument) -> String {
        switch document {
        case .job(let job): encode(job)
        case .group(let group): encode(group)
        }
    }

    /// The file text for a group: its name, then its jobs in run order.
    public static func encode(_ group: JobGroup) -> String {
        var lines = ["name: \(scalar(group.name))"]
        lines += descriptionLines(group.description)
        guard !group.jobs.isEmpty else {
            return (lines + ["jobs: []"]).joined(separator: "\n") + "\n"
        }
        lines.append("jobs:")
        let written = idsToWrite(group)
        for (index, job) in group.jobs.enumerated() {
            let own = written.contains(index) ? Job.localID(of: job.id) : nil
            for (number, line) in self.lines(for: job, ownID: own).enumerated() {
                lines.append((number == 0 ? "  - " : "    ") + line)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Which jobs need their id written out: those whose name alone would give a different id on reading.
    private static func idsToWrite(_ group: JobGroup) -> Set<Int> {
        var written: Set<Int> = []
        while true {
            var taken = Set(written.map { Job.localID(of: group.jobs[$0].id) })
            var grew = false
            for (index, job) in group.jobs.enumerated() where !written.contains(index) {
                if free(slug(job.name), taken: &taken) != Job.localID(of: job.id) {
                    written.insert(index)
                    grew = true
                }
            }
            if !grew { return written }
        }
    }

    private static func descriptionLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        guard text.contains("\n"), !text.contains("\r"), !text.contains("\t"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ["description: \(scalar(text))"]
        }
        var parts = text.components(separatedBy: "\n")
        let trailing = text.hasSuffix("\n")
        if trailing { parts.removeLast() }
        let indicator = trailing ? (text.hasSuffix("\n\n") ? "|2+" : "|2") : "|2-"
        return ["description: " + indicator] + parts.map { "  " + $0 }
    }

    private static func lines(for job: Job, ownID: String?) -> [String] {
        var lines: [String] = []
        if let ownID { lines.append("id: \(scalar(ownID))") }
        lines += ["name: \(scalar(job.name))"]
        lines += descriptionLines(job.description)
        lines.append("run: \(scalar(job.run))")
        if !job.arguments.isEmpty {
            lines.append("args: [\(job.arguments.map(argument).joined(separator: ", "))]")
        }
        let nested = job.startTriggers.count > 1 || job.startTriggers.first?.source != nil
        if nested { lines.append("start_triggers:") }
        for trigger in job.startTriggers {
            let prefix = nested ? "  - " : ""
            switch trigger {
            case .afterSuccess(let id):
                lines.append(prefix + "after_success: \(scalar(id))")
            case .every(let minutes):
                lines.append(prefix + "every: \(max(1, minutes))m")
            case .at(let time, let days):
                lines.append(prefix + "at: \"\(time.string)\"")
                if !days.isEmpty {
                    lines.append((nested ? "    " : "") + "days: [\(days.sorted().map(\.rawValue).joined(separator: ", "))]")
                }
            }
        }
        // Pausing stops a schedule, so a job without one has nothing to pause.
        if !job.enabled, job.schedule != .manual { lines.append("enabled: false") }
        return lines
    }

    /// One argument in a flow list: options such as "-v" or "--out=x" stay bare, like other plain words.
    static func argument(_ value: String) -> String {
        value.wholeMatch(of: /-{1,2}[A-Za-z0-9_][A-Za-z0-9_.=\/-]*/) != nil ? value : scalar(value)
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
