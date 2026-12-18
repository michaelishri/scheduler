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
public struct TimeOfDay: Equatable, Hashable, Sendable, Codable {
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

/// When a job runs.
public enum Schedule: Equatable, Sendable, Codable {
    /// Every so many minutes, aligned to the clock from midnight.
    case every(minutes: Int)
    /// At a time of day. An empty set of days means every day.
    case at(TimeOfDay, days: Set<Weekday>)
    /// No schedule: the job runs only when it is started, by hand or as part of its group.
    case manual
}

/// One job: a script and when to run it.
///
/// A job on its own lives in its own file, and `id` is that file's name without ".yaml".
/// A job in a group lives in the group's file, and `id` is "<group id>/<the job's id in that file>".
public struct Job: Equatable, Sendable, Identifiable, Codable {
    public var id: String
    public var name: String
    /// The script path as written in the file; may start with "~".
    public var run: String
    /// Passed to the script, each one as it is: no shell sees them.
    public var arguments: [String]
    public var schedule: Schedule
    public var enabled: Bool

    public init(id: String, name: String, run: String, arguments: [String] = [], schedule: Schedule, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.run = run
        self.arguments = arguments
        self.schedule = schedule
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey { case id, name, run, arguments, schedule, enabled }

    /// A job sent by an older copy of the app has no arguments.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        run = try container.decode(String.self, forKey: .run)
        arguments = try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
        schedule = try container.decode(Schedule.self, forKey: .schedule)
        enabled = try container.decode(Bool.self, forKey: .enabled)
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
    public var isSchedulable: Bool { enabled && scriptURL != nil && schedule != .manual }

    /// True when the job has no schedule of its own.
    public var isManual: Bool { schedule == .manual }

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
            return steady(home.appendingPathComponent(String(trimmed.dropFirst(2))).standardizedFileURL)
        }
        if trimmed.hasPrefix("/") {
            return steady(URL(fileURLWithPath: trimmed).standardizedFileURL)
        }
        return steady(home.appendingPathComponent(trimmed).standardizedFileURL)
    }

    /// The same URL for a path whether or not its file exists. Standardizing writes "/private/tmp/x" as
    /// "/tmp/x" only while the file is there, so a script that is deleted would otherwise change its
    /// URL, and whatever is keyed by it (the script open in the editor) would lose it.
    private static func steady(_ url: URL) -> URL {
        let path = url.path
        for folder in ["/private/tmp", "/private/var", "/private/etc"] where path == folder || path.hasPrefix(folder + "/") {
            return URL(fileURLWithPath: String(path.dropFirst("/private".count)))
        }
        return url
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
