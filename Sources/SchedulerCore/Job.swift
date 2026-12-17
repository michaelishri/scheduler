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
public struct TimeOfDay: Equatable, Hashable, Sendable {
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
public enum Schedule: Equatable, Sendable {
    /// Every so many minutes, aligned to the clock from midnight.
    case every(minutes: Int)
    /// At a time of day. An empty set of days means every day.
    case at(TimeOfDay, days: Set<Weekday>)
}

/// One job: a script and when to run it. `id` is the job file's name without ".yaml".
public struct Job: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The script path as written in the file; may start with "~".
    public var run: String
    public var schedule: Schedule
    public var enabled: Bool

    public init(id: String, name: String, run: String, schedule: Schedule, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.run = run
        self.schedule = schedule
        self.enabled = enabled
    }

    /// The script as a file URL, or nil when no path has been entered yet.
    public var scriptURL: URL? { Job.expand(run) }

    /// True when the job has a script path and is switched on, so the scheduler should time it.
    public var isSchedulable: Bool { enabled && scriptURL != nil }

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
