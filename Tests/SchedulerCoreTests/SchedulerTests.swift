import Foundation
import Testing
@testable import SchedulerCore

/// A clock the test moves by hand.
@MainActor
final class FakeClock: SchedulerClock {
    var now: Date
    private(set) var wakeAt: Date?
    private var handler: (@MainActor () -> Void)?

    init(_ now: Date) { self.now = now }

    func wake(at date: Date, handler: @escaping @MainActor () -> Void) {
        wakeAt = date
        self.handler = handler
    }

    func cancelWake() {
        wakeAt = nil
        handler = nil
    }

    /// Time passes normally: every wake-up on the way fires at its own time.
    func advance(to date: Date) {
        while let due = wakeAt, due <= date {
            now = due
            fire()
        }
        now = date
    }

    /// The Mac sleeps: the clock jumps and the pending wake-up fires once, late.
    func sleep(until date: Date) {
        now = date
        if let due = wakeAt, due <= date { fire() }
    }

    private func fire() {
        let pending = handler
        wakeAt = nil
        handler = nil
        pending?()
    }
}

@MainActor
@Suite struct SchedulerTests {
    let calendar = testCalendar()

    func job(_ id: String, _ schedule: Schedule, enabled: Bool = true, run: String = "/bin/echo") -> Job {
        Job(id: id, name: id, run: run, schedule: schedule, enabled: enabled)
    }

    func at(_ text: String, _ days: Set<Weekday> = []) -> Schedule { .at(TimeOfDay(string: text)!, days: days) }

    @Test func firesEachJobAtItsTime() {
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let scheduler = Scheduler(clock: clock, calendar: calendar)
        var fired: [String] = []
        scheduler.onFire = { id, due in fired.append("\(id)@\(ScheduleText.started(due, now: clock.now, calendar: calendar))") }
        scheduler.setJobs([job("disk", .every(minutes: 15)), job("repos", .every(minutes: 30)), job("logs", at("23:45"))])

        #expect(scheduler.nextRuns["disk"] == date("2026-12-17 14:45:00"))
        #expect(scheduler.nextRuns["repos"] == date("2026-12-17 15:00:00"))
        #expect(scheduler.nextRuns["logs"] == date("2026-12-17 23:45:00"))
        #expect(clock.wakeAt == date("2026-12-17 14:45:00"))

        clock.advance(to: date("2026-12-17 15:01:00"))
        #expect(fired == ["disk@Today 14:45", "disk@Today 15:00", "repos@Today 15:00"])
        #expect(scheduler.nextRuns["disk"] == date("2026-12-17 15:15:00"))
    }

    @Test func pausedJobsAndJobsWithoutAScriptAreNotScheduled() {
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let scheduler = Scheduler(clock: clock, calendar: calendar)
        scheduler.setJobs([job("paused", .every(minutes: 5), enabled: false), job("empty", .every(minutes: 5), run: "")])
        #expect(scheduler.nextRuns.isEmpty)
        #expect(clock.wakeAt == nil)
    }

    @Test func aJobMissedDuringSleepRunsOnceOnWakeIfItHasATimeOfDay() {
        let clock = FakeClock(date("2026-12-17 22:00:00"))
        let scheduler = Scheduler(clock: clock, calendar: calendar)
        var fired: [String] = []
        scheduler.onFire = { id, _ in fired.append(id) }
        scheduler.setJobs([job("backup", at("02:00")), job("disk", .every(minutes: 15))])

        // Asleep from 22:00 until 07:10 two days later: several 02:00s and many quarter hours went by.
        clock.sleep(until: date("2026-12-19 07:10:00"))
        #expect(fired == ["backup"])
        #expect(scheduler.nextRuns["backup"] == date("2026-12-20 02:00:00"))
        #expect(scheduler.nextRuns["disk"] == date("2026-12-19 07:15:00"))

        // Awake again: the interval job simply resumes.
        clock.advance(to: date("2026-12-19 07:16:00"))
        #expect(fired == ["backup", "disk"])
    }

    @Test func aSlightlyLateTimerStillCountsAsOnTime() {
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let scheduler = Scheduler(clock: clock, calendar: calendar)
        var fired: [String] = []
        scheduler.onFire = { id, _ in fired.append(id) }
        scheduler.setJobs([job("disk", .every(minutes: 15))])
        clock.sleep(until: date("2026-12-17 14:45:40"))
        #expect(fired == ["disk"])
    }

    @Test func changingAScheduleRecomputesOnlyThatJob() {
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let scheduler = Scheduler(clock: clock, calendar: calendar)
        scheduler.setJobs([job("disk", .every(minutes: 15)), job("logs", at("23:45"))])
        clock.now = date("2026-12-17 14:41:00")
        scheduler.setJobs([job("disk", .every(minutes: 10)), job("logs", at("23:45"))])
        #expect(scheduler.nextRuns["disk"] == date("2026-12-17 14:50:00"))
        #expect(scheduler.nextRuns["logs"] == date("2026-12-17 23:45:00"))
        #expect(clock.wakeAt == date("2026-12-17 14:50:00"))

        // Pausing removes it; resuming schedules it from now.
        scheduler.setJobs([job("disk", .every(minutes: 10), enabled: false), job("logs", at("23:45"))])
        #expect(scheduler.nextRuns["disk"] == nil)
        clock.now = date("2026-12-17 15:07:00")
        scheduler.setJobs([job("disk", .every(minutes: 10)), job("logs", at("23:45"))])
        #expect(scheduler.nextRuns["disk"] == date("2026-12-17 15:10:00"))
    }

    @Test func aClockChangeFiresNothing() {
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let scheduler = Scheduler(clock: clock, calendar: calendar)
        var fired = 0
        scheduler.onFire = { _, _ in fired += 1 }
        scheduler.setJobs([job("logs", at("23:45"))])
        clock.now = date("2026-12-18 08:00:00")
        scheduler.clockChanged()
        #expect(fired == 0)
        #expect(scheduler.nextRuns["logs"] == date("2026-12-18 23:45:00"))
    }
}

@Suite struct ScheduleTextTests {
    let calendar = testCalendar()

    @Test func summaries() {
        #expect(ScheduleText.summary(.every(minutes: 15)) == "Every 15 min")
        #expect(ScheduleText.summary(.every(minutes: 60)) == "Every hour")
        #expect(ScheduleText.summary(.every(minutes: 120)) == "Every 2 hours")
        #expect(ScheduleText.summary(.every(minutes: 1)) == "Every minute")
        #expect(ScheduleText.summary(.at(TimeOfDay(string: "02:00")!, days: [])) == "Daily at 02:00")
        #expect(ScheduleText.summary(.at(TimeOfDay(string: "09:30")!, days: [.mon])) == "Mondays at 09:30")
        #expect(ScheduleText.summary(.at(TimeOfDay(string: "09:30")!, days: Weekday.weekdays)) == "Weekdays at 09:30")
        #expect(ScheduleText.summary(.at(TimeOfDay(string: "09:30")!, days: [.wed, .mon])) == "Mon, Wed at 09:30")
    }

    @Test func nextRunPhrases() {
        let now = date("2026-12-17 14:39:00")
        #expect(ScheduleText.next(date("2026-12-17 14:45:00"), now: now, calendar: calendar) == "in 6 min")
        #expect(ScheduleText.next(date("2026-12-17 14:39:30"), now: now, calendar: calendar) == "in under a minute")
        #expect(ScheduleText.next(date("2026-12-17 23:45:00"), now: now, calendar: calendar) == "today at 23:45")
        #expect(ScheduleText.next(date("2026-12-18 02:00:00"), now: now, calendar: calendar) == "tomorrow at 02:00")
        #expect(ScheduleText.next(date("2026-12-21 09:30:00"), now: now, calendar: calendar) == "Mon 21 Dec at 09:30")
        #expect(ScheduleText.nextShort(date("2026-12-17 14:45:00"), now: now, calendar: calendar) == "in 6 min")
        #expect(ScheduleText.nextShort(date("2026-12-17 23:45:00"), now: now, calendar: calendar) == "today 23:45")
        #expect(ScheduleText.nextShort(date("2026-12-18 02:00:00"), now: now, calendar: calendar) == "tomorrow 02:00")
        #expect(ScheduleText.nextShort(date("2026-12-21 09:30:00"), now: now, calendar: calendar) == "Mon 21 Dec")
    }

    @Test func startedPhrases() {
        let now = date("2026-12-17 14:39:00")
        #expect(ScheduleText.started(date("2026-12-17 14:30:00"), now: now, calendar: calendar) == "Today 14:30")
        #expect(ScheduleText.started(date("2026-12-16 02:00:00"), now: now, calendar: calendar) == "Yesterday 02:00")
        #expect(ScheduleText.started(date("2026-12-15 02:00:00"), now: now, calendar: calendar) == "Tue 15 Dec 02:00")
        #expect(ScheduleText.started(date("2025-12-15 02:00:00"), now: now, calendar: calendar) == "15 Dec 2025 02:00")
    }

    @Test func durations() {
        #expect(ScheduleText.duration(0.42) == "0.4s")
        #expect(ScheduleText.duration(31.2) == "31.2s")
        #expect(ScheduleText.duration(252) == "4m 12s")
        #expect(ScheduleText.duration(3900) == "1h 05m")
        #expect(ScheduleText.elapsed(7.9) == "0:07")
        #expect(ScheduleText.elapsed(72) == "1:12")
        #expect(ScheduleText.elapsed(3723) == "1:02:03")
    }
}
