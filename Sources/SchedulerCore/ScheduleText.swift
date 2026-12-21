import Foundation

/// The short phrases the interface uses for schedules, dates and durations.
public enum ScheduleText {
    private static let dayNames: [Weekday: (short: String, plural: String)] = [
        .mon: ("Mon", "Mondays"), .tue: ("Tue", "Tuesdays"), .wed: ("Wed", "Wednesdays"), .thu: ("Thu", "Thursdays"),
        .fri: ("Fri", "Fridays"), .sat: ("Sat", "Saturdays"), .sun: ("Sun", "Sundays"),
    ]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Every 15 min", "Daily at 02:00", "Mondays at 09:30".
    public static func summary(_ schedule: Schedule) -> String {
        switch schedule {
        case .every(let minutes):
            if minutes <= 1 { return "Every minute" }
            if minutes == 60 { return "Every hour" }
            if minutes % 60 == 0 { return "Every \(minutes / 60) hours" }
            return "Every \(minutes) min"
        case .at(let time, let days):
            return "\(self.days(days)) at \(time.string)"
        case .triggers(let items):
            if items.isEmpty { return "Manual" }
            if items.count == 1, let only = items.first {
                if let id = only.source { return "After \(id) succeeds" }
                if let clock = only.clockSchedule { return summary(clock) }
            }
            return "\(items.count) start triggers"
        case .manual:
            return "Manual"
        }
    }

    /// "Daily", "Weekdays", "Weekends", "Mondays" or "Mon, Wed".
    public static func days(_ days: Set<Weekday>) -> String {
        if days.isEmpty || days.count == 7 { return "Daily" }
        if days == Weekday.weekdays { return "Weekdays" }
        if days == Weekday.weekend { return "Weekends" }
        if days.count == 1, let only = days.first { return dayNames[only]?.plural ?? only.rawValue }
        return days.sorted().map { dayNames[$0]?.short ?? $0.rawValue }.joined(separator: ", ")
    }

    /// How far away a due time is: "in 6 min", "today at 23:45", "tomorrow at 02:00", "Mon 21 Dec at 09:30".
    public static func next(_ date: Date, now: Date, calendar: Calendar) -> String {
        let delta = date.timeIntervalSince(now)
        if delta < 60 { return "in under a minute" }
        if delta < 3600 { return "in \(Int((delta / 60).rounded(.up))) min" }
        return "\(day(date, now: now, calendar: calendar, lowercase: true)) at \(clock(date, calendar))"
    }

    /// The same, kept short for narrow places: "in 6 min", "today 23:45", "tomorrow 02:00", "Mon 21 Dec".
    public static func nextShort(_ date: Date, now: Date, calendar: Calendar) -> String {
        let delta = date.timeIntervalSince(now)
        if delta < 3600 { return next(date, now: now, calendar: calendar) }
        let day = day(date, now: now, calendar: calendar, lowercase: true)
        return day == "today" || day == "tomorrow" ? "\(day) \(clock(date, calendar))" : day
    }

    /// When something last ran, kept short for a list: "09:30" today, otherwise "Yesterday" or "Fri 18 Dec".
    public static func lastRan(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = day(date, now: now, calendar: calendar, lowercase: false)
        return day == "Today" ? clock(date, calendar) : day
    }

    /// How long a run has been going, in whole seconds: "18s", "1m 12s", "1h 05m".
    public static func running(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        if whole < 60 { return "\(whole)s" }
        if whole < 3600 { return "\(whole / 60)m \(String(format: "%02d", whole % 60))s" }
        return "\(whole / 3600)h \(String(format: "%02d", (whole % 3600) / 60))m"
    }

    /// When a run started: "Today 14:30", "Yesterday 02:00", "Tue 15 Dec 02:00".
    public static func started(_ date: Date, now: Date, calendar: Calendar) -> String {
        "\(day(date, now: now, calendar: calendar, lowercase: false)) \(clock(date, calendar))"
    }

    private static func day(_ date: Date, now: Date, calendar: Calendar, lowercase: Bool) -> String {
        let today = calendar.startOfDay(for: now)
        let that = calendar.startOfDay(for: date)
        let offset = calendar.dateComponents([.day], from: today, to: that).day ?? 0
        switch offset {
        case 0: return lowercase ? "today" : "Today"
        case 1: return lowercase ? "tomorrow" : "Tomorrow"
        case -1: return lowercase ? "yesterday" : "Yesterday"
        default:
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
            let weekday = Weekday(calendarNumber: parts.weekday ?? 1).flatMap { dayNames[$0]?.short } ?? ""
            let month = months[max(0, min(11, (parts.month ?? 1) - 1))]
            let sameYear = parts.year == calendar.component(.year, from: now)
            return sameYear ? "\(weekday) \(parts.day ?? 0) \(month)" : "\(parts.day ?? 0) \(month) \(parts.year ?? 0)"
        }
    }

    private static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// How long a finished run took: "0.4s", "31.2s", "4m 12s", "1h 05m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let seconds = max(0, seconds)
        if seconds < 59.95 { return String(format: "%.1fs", seconds) }
        let whole = Int(seconds.rounded())
        if whole < 3600 { return "\(whole / 60)m \(String(format: "%02d", whole % 60))s" }
        return "\(whole / 3600)h \(String(format: "%02d", (whole % 3600) / 60))m"
    }

    /// A running clock: "0:07", "1:12", "1:02:03".
    public static func elapsed(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        if whole < 3600 { return "\(whole / 60):\(String(format: "%02d", whole % 60))" }
        return "\(whole / 3600):\(String(format: "%02d", (whole % 3600) / 60)):\(String(format: "%02d", whole % 60))"
    }
}
