import Foundation

extension Schedule {
    /// The first time this schedule fires strictly after `date`.
    public func nextRun(after date: Date, calendar: Calendar) -> Date? {
        switch self {
        case .triggers(let list):
            return list.compactMap { $0.clockSchedule?.nextRun(after: date, calendar: calendar) }.min()
        case .manual:
            return nil

        case .every(let minutes):
            // A grid counted from midnight, so "every 15 min" means :00, :15, :30, :45.
            let step = TimeInterval(max(1, minutes) * 60)
            let midnight = calendar.startOfDay(for: date)
            guard let nextMidnight = calendar.date(byAdding: .day, value: 1, to: midnight) else { return nil }
            let elapsed = date.timeIntervalSince(midnight)
            let candidate = midnight.addingTimeInterval((floor(elapsed / step) + 1) * step)
            return min(candidate, nextMidnight)

        case .at(let time, let days):
            var parts = DateComponents()
            parts.hour = time.hour
            parts.minute = time.minute
            parts.second = 0
            var cursor = date
            // At most a week of candidates is needed to land on an allowed day.
            for _ in 0..<8 {
                guard let candidate = calendar.nextDate(
                    after: cursor, matching: parts,
                    matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward
                ) else { return nil }
                if days.isEmpty { return candidate }
                if let day = Weekday(calendarNumber: calendar.component(.weekday, from: candidate)), days.contains(day) {
                    return candidate
                }
                cursor = candidate
            }
            return nil
        }
    }
}
