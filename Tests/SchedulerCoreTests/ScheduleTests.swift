import Foundation
import Testing
@testable import SchedulerCore

/// A fixed calendar so the tests do not depend on where they run.
func testCalendar(_ zone: String = "Europe/London") -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.locale = Locale(identifier: "en_GB")
    return calendar
}

func date(_ text: String, _ calendar: Calendar = testCalendar()) -> Date {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.date(from: text)!
}

@Suite struct ScheduleTests {
    let calendar = testCalendar()

    @Test func everyIsAlignedToTheClock() {
        let schedule = Schedule.every(minutes: 15)
        #expect(schedule.nextRun(after: date("2026-12-17 14:39:10"), calendar: calendar) == date("2026-12-17 14:45:00"))
        #expect(schedule.nextRun(after: date("2026-12-17 14:45:00"), calendar: calendar) == date("2026-12-17 15:00:00"))
        #expect(schedule.nextRun(after: date("2026-12-17 23:50:00"), calendar: calendar) == date("2026-12-18 00:00:00"))
    }

    @Test func everyRestartsAtMidnightWhenTheStepDoesNotDivideADay() {
        let schedule = Schedule.every(minutes: 7 * 60)
        #expect(schedule.nextRun(after: date("2026-12-17 21:30:00"), calendar: calendar) == date("2026-12-18 00:00:00"))
        #expect(schedule.nextRun(after: date("2026-12-18 00:00:00"), calendar: calendar) == date("2026-12-18 07:00:00"))
    }

    @Test func atRunsTodayOrTomorrow() throws {
        let schedule = Schedule.at(try #require(TimeOfDay(string: "02:00")), days: [])
        #expect(schedule.nextRun(after: date("2026-12-17 01:59:59"), calendar: calendar) == date("2026-12-17 02:00:00"))
        #expect(schedule.nextRun(after: date("2026-12-17 02:00:00"), calendar: calendar) == date("2026-12-18 02:00:00"))
    }

    @Test func atHonoursDays() throws {
        // 17 December 2026 is a Thursday.
        let mondays = Schedule.at(try #require(TimeOfDay(string: "09:30")), days: [.mon])
        #expect(mondays.nextRun(after: date("2026-12-17 14:00:00"), calendar: calendar) == date("2026-12-21 09:30:00"))
        let weekdays = Schedule.at(try #require(TimeOfDay(string: "09:30")), days: Weekday.weekdays)
        #expect(weekdays.nextRun(after: date("2026-12-18 10:00:00"), calendar: calendar) == date("2026-12-21 09:30:00"))
        #expect(weekdays.nextRun(after: date("2026-12-17 14:00:00"), calendar: calendar) == date("2026-12-18 09:30:00"))
    }

    @Test func atSkipsForwardWhenTheClockJumpsOverTheTime() throws {
        // Clocks go forward in London on 29 March 2026: 01:00 becomes 02:00, so 01:30 does not exist.
        let schedule = Schedule.at(try #require(TimeOfDay(string: "01:30")), days: [])
        let next = try #require(schedule.nextRun(after: date("2026-03-28 12:00:00"), calendar: calendar))
        #expect(next == date("2026-03-29 02:00:00"))
    }

    @Test func atRunsOnceWhenTheClockRepeatsAnHour() throws {
        // Clocks go back in London on 25 October 2026: 01:30 happens twice.
        let schedule = Schedule.at(try #require(TimeOfDay(string: "01:30")), days: [])
        let first = try #require(schedule.nextRun(after: date("2026-10-24 12:00:00"), calendar: calendar))
        let second = try #require(schedule.nextRun(after: first, calendar: calendar))
        #expect(second.timeIntervalSince(first) > 23 * 3600)
    }

    @Test func everyKeepsItsGridOnAShortDay() {
        let schedule = Schedule.every(minutes: 60)
        let next = schedule.nextRun(after: date("2026-03-29 00:30:00"), calendar: calendar)
        #expect(next == date("2026-03-29 00:30:00").addingTimeInterval(30 * 60))
    }

    @Test func timeOfDayParsing() {
        #expect(TimeOfDay(string: "09:30")?.string == "09:30")
        #expect(TimeOfDay(string: "9:05")?.string == "09:05")
        #expect(TimeOfDay(string: "24:00") == nil)
        #expect(TimeOfDay(string: "09:60") == nil)
        #expect(TimeOfDay(string: "0930") == nil)
        #expect(TimeOfDay(string: "09:3") == nil)
    }

    @Test func scriptPathExpansion() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(Job.expand("~/scripts/a.sh", home: home)?.path == "/Users/someone/scripts/a.sh")
        #expect(Job.expand("/opt/a.sh", home: home)?.path == "/opt/a.sh")
        #expect(Job.expand("scripts/a.sh", home: home)?.path == "/Users/someone/scripts/a.sh")
        #expect(Job.expand("", home: home) == nil)
        #expect(Job.expand("~/scripts/", home: home) == nil)
        // A script's URL does not depend on whether its file exists: "/private/tmp" is written "/tmp" either way.
        let name = "sched-expand-\(UUID().uuidString.prefix(8)).sh"
        let missing = Job.expand("/private/tmp/\(name)", home: home)
        #expect(missing?.path == "/tmp/\(name)" && Job.expand("/tmp/\(name)", home: home) == missing)
        FileManager.default.createFile(atPath: "/private/tmp/\(name)", contents: Data())
        defer { try? FileManager.default.removeItem(atPath: "/private/tmp/\(name)") }
        #expect(Job.expand("/private/tmp/\(name)", home: home) == missing)
        #expect(Job.expand("/private/tmpfile.sh", home: home)?.path == "/private/tmpfile.sh")
        #expect(Job.abbreviate(URL(fileURLWithPath: "/Users/someone/scripts/a.sh"), home: home) == "~/scripts/a.sh")
        #expect(Job.abbreviate(URL(fileURLWithPath: "/opt/a.sh"), home: home) == "/opt/a.sh")
    }
}
