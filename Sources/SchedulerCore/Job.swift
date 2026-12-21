import Foundation

/// A day of the week, spelled the way job files spell it.
public enum Weekday: String, CaseIterable, Sendable, Codable, Comparable {
    case mon, tue, wed, thu, fri, sat, sun

    /// The number `Calendar` uses for this day: 1 is Sunday.
    public var calendarNumber: Int {
        switch self {
        case .sun: 1
        case .mon: 2
        case .tue: 3
        case .wed: 4
        case .thu: 5
        case .fri: 6
        case .sat: 7
        }
    }

    public init?(calendarNumber: Int) {
        guard let day = Weekday.allCases.first(where: { $0.calendarNumber == calendarNumber }) else { return nil }
        self = day
    }

    private var position: Int { Weekday.allCases.firstIndex(of: self) ?? 0 }

    public static func < (lhs: Weekday, rhs: Weekday) -> Bool { lhs.position < rhs.position }

    public static let weekdays: Set<Weekday> = [.mon, .tue, .wed, .thu, .fri]
    public static let weekend: Set<Weekday> = [.sat, .sun]
}

/// A wall-clock time, 24-hour.
public struct TimeOfDay: Codable, Equatable, Hashable, Sendable {
    public var hour: Int
    public var minute: Int

    public init?(hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    /// Reads "9:30" or "09:30".
    public init?(string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              (1...2).contains(parts[0].count), parts[1].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }),
              let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        self.init(hour: hour, minute: minute)
    }

    public var string: String { String(format: "%02d:%02d", hour, minute) }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

public enum StartTrigger: Hashable, Sendable, Codable {
    case every(minutes: Int)
    case at(TimeOfDay, days: Set<Weekday>)
    case afterSuccess(jobID: String)

    public var source: String? {
        if case .afterSuccess(let id) = self { return id }
        return nil
    }

    public var clockSchedule: Schedule? {
        switch self {
        case .every(let minutes): .every(minutes: minutes)
        case .at(let time, let days): .at(time, days: days)
        case .afterSuccess: nil
        }
    }

    public var normalized: Self {
        if case .at(let time, let days) = self, days.count == 7 { return .at(time, days: []) }
        return self
    }
}

/// Compatibility with single-schedule callers.
public enum Schedule: Equatable, Sendable {
    /// Every so many minutes, aligned to the clock from midnight.
    case every(minutes: Int)
    /// At a time of day. An empty set of days means every day.
    case at(TimeOfDay, days: Set<Weekday>)
    /// No schedule: the job runs only when it is started, by hand or as part of its group.
    case manual
    case triggers([StartTrigger])

    public var startTriggers: [StartTrigger] {
        switch self {
        case .manual: []
        case .every(let minutes): [.every(minutes: minutes)]
        case .at(let time, let days): [.at(time, days: days)]
        case .triggers(let items): items
        }
    }
}

/// One job: a script and when to run it.
///
/// A job on its own lives in its own file, and `id` is that file's name without ".yaml".
/// A job in a group lives in the group's file, and `id` is "<group id>/<the job's id in that file>".
public struct Job: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var description: String = ""
    /// The script path as written in the file; may start with "~".
    public var run: String
    /// Passed to the script, each one as it is: no shell sees them.
    public var arguments: [String]
    public var startTriggers: [StartTrigger]
    public var schedule: Schedule {
        get {
            if startTriggers.isEmpty { return .manual }
            if startTriggers.count == 1, let clock = startTriggers.first?.clockSchedule { return clock }
            return .triggers(startTriggers)
        }
        set { startTriggers = newValue.startTriggers }
    }
    public var enabled: Bool

    public init(id: String, name: String, description: String = "", run: String, arguments: [String] = [],
                startTriggers: [StartTrigger], enabled: Bool = true) {
        self.init(id: id, name: name, description: description, run: run, arguments: arguments,
                  schedule: .triggers(startTriggers), enabled: enabled)
    }

    public init(id: String, name: String, description: String = "", run: String, arguments: [String] = [], schedule: Schedule, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.description = description
        self.run = run
        self.arguments = arguments
        self.startTriggers = schedule.startTriggers
        self.enabled = enabled
    }

    /// The prefix of the ids given to new jobs: SCH-1, SCH-2…
    public static let numberedPrefix = "SCH-"

    /// The number in an id such as "SCH-12" (or "group/SCH-12"), or nil for any other id.
    public static func number(in id: String) -> Int? {
        let local = localID(of: id)
        guard local.hasPrefix(numberedPrefix) else { return nil }
        let digits = local.dropFirst(numberedPrefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// The script as a file URL, or nil when no path has been entered yet.
    public var scriptURL: URL? { Job.expand(run) }

    /// True when the job has a schedule and a script path and is switched on, so the scheduler should time it.
    public var isSchedulable: Bool { enabled && scriptURL != nil && startTriggers.contains { $0.source == nil } }

    /// True when the job has no schedule of its own.
    public var isManual: Bool { startTriggers.isEmpty }

    /// The group this job is in, if any.
    public var groupID: String? { Job.groupID(of: id) }

    /// The id of a job in a group.
    public static func id(group: String, local: String) -> String { group + "/" + local }

    /// The group part of a job id, or nil for a job on its own.
    public static func groupID(of id: String) -> String? {
        id.firstIndex(of: "/").map { String(id[..<$0]) }
    }

    /// The file a job lives in, without ".yaml": its group's, or its own.
    public static func fileID(of id: String) -> String { groupID(of: id) ?? id }

    /// The job's id within its file. For a job on its own that is the whole id.
    public static func localID(of id: String) -> String {
        id.firstIndex(of: "/").map { String(id[id.index(after: $0)...]) } ?? id
    }

    /// Expands "~" and treats a relative path as relative to the home folder.
    public static func expand(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("/") else { return nil }
        if trimmed == "~" { return nil }
        if trimmed.hasPrefix("~/") {
            return home.appendingPathComponent(String(trimmed.dropFirst(2))).standardizedFileURL
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL
        }
        return home.appendingPathComponent(trimmed).standardizedFileURL
    }

    /// Writes a path the short way, with "~" for the home folder.
    public static func abbreviate(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }
}
