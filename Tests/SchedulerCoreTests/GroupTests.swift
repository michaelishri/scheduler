import Foundation
import Testing
@testable import SchedulerCore

@Suite struct GroupFileTests {
    let backup = """
    name: Nightly backup
    jobs:
      - name: Dump databases
        run: ~/scripts/dump.sh
        at: "01:30"
      - name: Sync to NAS
        run: ~/scripts/sync.sh
      - id: prune
        name: Prune old backups
        run: ~/scripts/prune.sh
        every: 2h
        enabled: false

    """

    func group(_ text: String, id: String = "backup") throws -> JobGroup {
        guard case .group(let group) = try JobFile.decodeDocument(text, id: id) else {
            throw JobFileError(line: nil, message: "not a group")
        }
        return group
    }

    func failure(_ text: String) -> JobFileError? {
        do {
            _ = try JobFile.decodeDocument(text, id: "x")
            return nil
        } catch {
            return error as? JobFileError
        }
    }

    @Test func aJobWithNoScheduleIsManual() throws {
        let job = try JobFile.decode("name: Clean caches\nrun: ~/clean.sh\n", id: "clean")
        #expect(job.schedule == .manual)
        #expect(job.isManual && !job.isSchedulable)
        #expect(JobFile.encode(job) == "name: Clean caches\nrun: ~/clean.sh\n")
        #expect(ScheduleText.summary(.manual) == "Manual")
        #expect(Schedule.manual.nextRun(after: Date(), calendar: testCalendar()) == nil)
    }

    @Test func aManualJobHasNothingToPause() throws {
        // Read as written, but "enabled" is not written back: there is no schedule for it to stop.
        let job = try JobFile.decode("name: a\nrun: b\nenabled: false\n", id: "a")
        #expect(job.schedule == .manual && !job.enabled)
        #expect(JobFile.encode(job) == "name: a\nrun: b\n")
    }

    @Test func aFileWithAJobsListIsAGroup() throws {
        let group = try group(backup)
        #expect(group.id == "backup")
        #expect(group.name == "Nightly backup")
        #expect(group.jobs.map(\.id) == ["backup/dump-databases", "backup/sync-to-nas", "backup/prune"])
        #expect(group.jobs.map(\.name) == ["Dump databases", "Sync to NAS", "Prune old backups"])
        #expect(group.jobs[0].schedule == .at(TimeOfDay(hour: 1, minute: 30)!, days: []))
        #expect(group.jobs[1].schedule == .manual)
        #expect(group.jobs[2].schedule == .every(minutes: 120))
        #expect(group.jobs.map(\.enabled) == [true, true, false])
        #expect(group.jobs[1].groupID == "backup")
        #expect(Job.localID(of: group.jobs[1].id) == "sync-to-nas")
    }

    @Test func aFileWithoutAJobsListIsOneJob() throws {
        guard case .job(let job) = try JobFile.decodeDocument("name: a\nrun: b\nevery: 5m\n", id: "solo") else {
            Issue.record("expected one job")
            return
        }
        #expect(job.id == "solo" && job.groupID == nil)
        #expect(Job.fileID(of: "solo") == "solo" && Job.fileID(of: "backup/dump") == "backup")
    }

    @Test func aGroupMayBeEmpty() throws {
        #expect(try group("name: Later\njobs: []\n").jobs.isEmpty)
        #expect(try group("name: Later\njobs:\n").jobs.isEmpty)
        #expect(JobFile.encode(JobGroup(id: "later", name: "Later")) == "name: Later\njobs: []\n")
    }

    @Test func jobsWithTheSameNameGetDifferentIds() throws {
        let group = try group("name: g\njobs:\n  - name: Build\n    run: a\n  - name: Build\n    run: b\n  - id: build-3\n    name: Other\n    run: c\n  - name: Build\n    run: d\n")
        // Ids written in the file are kept; the rest are numbered in file order around them.
        #expect(group.jobs.map { Job.localID(of: $0.id) } == ["build", "build-2", "build-3", "build-4"])
    }

    @Test func writesTheAgreedFormat() throws {
        let group = try group(backup)
        #expect(JobFile.encode(group) == """
        name: Nightly backup
        jobs:
          - name: Dump databases
            run: ~/scripts/dump.sh
            at: "01:30"
          - name: Sync to NAS
            run: ~/scripts/sync.sh
          - id: prune
            name: Prune old backups
            run: ~/scripts/prune.sh
            every: 2h
            enabled: false

        """.replacingOccurrences(of: "every: 2h", with: "every: 120m"))
    }

    @Test func anIdIsWrittenOnlyWhereTheNameWouldGiveAnotherOne() throws {
        var group = try group("name: g\njobs:\n  - name: Build site\n    run: a\n  - name: Publish\n    run: b\n")
        #expect(!JobFile.encode(group).contains("id:"))

        // Renamed: the id stays, so it has to be written down.
        group.jobs[0].name = "Build the site"
        let renamed = JobFile.encode(group)
        #expect(renamed.contains("  - id: build-site\n    name: Build the site\n"))
        #expect(!renamed.contains("id: publish"))
        #expect(try self.group(renamed, id: "backup") == group)
    }

    @Test(arguments: [
        ["a", "b", "c"], ["build", "build-2"], ["build-2", "build"], ["x", "build", "build-2", "build-3"],
        ["build-3", "build-2", "build"], ["new-job", "kept", "new-job-2"],
    ])
    func whatIsWrittenReadsBackTheSame(ids: [String]) throws {
        // Every job is called "Build", so only the ids tell them apart, in any order.
        let jobs = ids.map { Job(id: Job.id(group: "g", local: $0), name: "Build", run: "/bin/true", schedule: .manual) }
        let group = JobGroup(id: "g", name: "Group", jobs: jobs)
        #expect(try self.group(JobFile.encode(group), id: "g") == group)
        let reversed = JobGroup(id: "g", name: "Group", jobs: jobs.reversed())
        #expect(try self.group(JobFile.encode(reversed), id: "g") == reversed)
    }

    @Test func problemsInAGroupFileNameTheirLine() {
        #expect(failure("jobs: []\n")?.message == "Missing “name”: the group’s name.")
        #expect(failure("name: g\njobs: soon\n") == JobFileError(line: 2, message: "“jobs” should be a list, each job starting with “- name: …”."))
        #expect(failure("name: g\njobs:\n  - just text\n") == JobFileError(line: 3, message: "Each job should start with “- name: …”."))
        #expect(failure("name: g\nrun: x\njobs: []\n") == JobFileError(line: 2, message: "Unknown key “run”."))
        #expect(failure("name: g\njobs:\n  - name: a\n    run: b\n    evry: 5m\n") == JobFileError(line: 5, message: "Unknown key “evry”. Did you mean “every”?"))
        // A problem with no line of its own points at the job it is in.
        #expect(failure("name: g\njobs:\n  - name: a\n    run: b\n  - name: c\n") == JobFileError(line: 5, message: "Missing “run”: the script to run."))
        #expect(failure("name: g\njobs:\n  - id: a\n    name: a\n    run: b\n  - id: a\n    name: c\n    run: d\n") == JobFileError(line: 6, message: "Two jobs have the id “a”."))
        #expect(failure("name: g\njobs:\n  - id: a/b\n    name: a\n    run: b\n")?.line == 3)
        // A job on its own has no id in its file: the file name is its id.
        #expect(failure("id: a\nname: a\nrun: b\n") == JobFileError(line: 1, message: "Unknown key “id”."))
    }
}

@MainActor
@Suite struct GroupStoreTests {
    let folder = TempFolder()

    func makeStore() -> JobStore {
        let store = JobStore(
            directory: folder.url.appendingPathComponent("jobs"),
            cacheDirectory: folder.url.appendingPathComponent("last-valid")
        )
        let bin = folder.url.appendingPathComponent("trash")
        store.trash = { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        return store
    }

    func writeSamples() {
        folder.write("jobs/release.yaml", "name: Website release\njobs:\n  - name: Build site\n    run: /build\n  - name: Check links\n    run: /check\n  - name: Publish\n    run: /publish\n")
        folder.write("jobs/backup.yaml", "name: Nightly backup\njobs:\n  - name: Dump\n    run: /dump\n    at: \"01:30\"\n")
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevery: 15m\n")
        folder.write("jobs/caches.yaml", "name: Clean caches\nrun: /c\n")
    }

    @Test func descriptionsAndSearch() throws {
        let store = makeStore()
        let group = try store.createGroup(name: "Café", description: "first\n\n  second\n")
        var job = try store.create(name: "Report")
        job.run = "~/scripts/monthly.sh"
        job.description = "  héllo\n\n# notes: 😀\n\n"
        try store.update(job)
        #expect(try JobFile.decode(JobFile.encode(job), id: job.id) == job)
        let id = try store.move(job.id, toGroup: group.id)
        let loaded = makeStore()
        loaded.reload()
        let entry = try #require(loaded.entry(id))
        let parent = try #require(loaded.group(group.id))
        #expect(parent.description == group.description)
        #expect(entry.job.description == job.description)
        for term in ["REPORT", "hello", "monthly", "cafe", "second", "  "] {
            #expect(entry.job.matches(term, group: parent))
        }
        #expect(!entry.job.matches("absent", group: parent))
        try loaded.updateGroup(group.id, description: "")
        let loose = try loaded.removeFromGroup(id)
        #expect(loaded.entry(loose)?.job.description == job.description)
        #expect(loaded.group(group.id)?.description == "")
        #expect(throws: JobFileError.self) { try JobFile.decode("name: a\nrun: b\ndescription: []", id: "a") }
    }

    @Test func loadsGroupsThenJobsOnTheirOwn() {
        writeSamples()
        let store = makeStore()
        store.reload()
        #expect(store.groups.map(\.name) == ["Nightly backup", "Website release"])
        #expect(store.group("release")?.jobIDs == ["release/build-site", "release/check-links", "release/publish"])
        // Each group's jobs in run order, then the jobs in no group by name.
        #expect(store.entries.map(\.id) == ["backup/dump", "release/build-site", "release/check-links", "release/publish", "disk", "caches"])
        #expect(store.looseEntries.map(\.id) == ["disk", "caches"])
        #expect(store.entry("release/publish")?.groupID == "release")
        #expect(store.entry("release/publish")?.fileName == "release.yaml")
        #expect(store.entry("disk")?.groupID == nil)
        #expect(store.fileURL(for: "release/publish").lastPathComponent == "release.yaml")
        #expect(store.jobs.count == 6)
    }

    @Test func editingAJobInAGroupRewritesTheGroupsFile() throws {
        writeSamples()
        let store = makeStore()
        store.reload()
        var job = try #require(store.entry("release/check-links")?.job)
        job.name = "Check every link"
        job.schedule = .every(minutes: 30)
        try store.update(job)
        #expect(folder.read("jobs/release.yaml") == "name: Website release\njobs:\n  - name: Build site\n    run: /build\n  - id: check-links\n    name: Check every link\n    run: /check\n    every: 30m\n  - name: Publish\n    run: /publish\n")
        // The id, and so the run history, survives the new name; and reading the file back agrees.
        #expect(store.entry("release/check-links")?.job.name == "Check every link")
        let again = makeStore()
        again.reload()
        #expect(again.entries == store.entries && again.groups == store.groups)
    }

    @Test func createsGroupsAndJobsInThem() throws {
        let store = makeStore()
        store.reload()
        let group = try store.createGroup(name: "Website release")
        #expect(group.id == "website-release")
        #expect(folder.read("jobs/website-release.yaml") == "name: Website release\njobs: []\n")
        #expect(try store.createGroup(name: "Website release").id == "website-release-2")

        let first = try store.create(in: group.id)
        let second = try store.create(in: group.id)
        #expect(first.id == "website-release/SCH-1" && second.id == "website-release/SCH-2")
        // A job made in a group starts with no schedule; a job on its own starts hourly, as before.
        #expect(first.schedule == .manual)
        #expect(try store.create().schedule == .every(minutes: 60))
        #expect(folder.read("jobs/website-release.yaml") == "name: Website release\njobs:\n  - id: SCH-1\n    name: New job\n    run: \"\"\n  - id: SCH-2\n    name: New job\n    run: \"\"\n")

        try store.renameGroup(group.id, to: "Site")
        #expect(store.group(group.id)?.name == "Site")
        #expect(folder.read("jobs/website-release.yaml")?.hasPrefix("name: Site\n") == true)
    }

    @Test func reorderingChangesTheRunOrderInTheFile() throws {
        writeSamples()
        let store = makeStore()
        store.reload()
        try store.reorder("release", from: 2, to: 0)
        #expect(store.group("release")?.jobIDs == ["release/publish", "release/build-site", "release/check-links"])
        #expect(folder.read("jobs/release.yaml") == "name: Website release\njobs:\n  - name: Publish\n    run: /publish\n  - name: Build site\n    run: /build\n  - name: Check links\n    run: /check\n")
        try store.reorder("release", from: 0, to: 1)
        #expect(store.entries(in: "release").map(\.job.name) == ["Build site", "Publish", "Check links"])
        // Out of range, or no move at all: nothing happens.
        try store.reorder("release", from: 0, to: 7)
        try store.reorder("release", from: 1, to: 1)
        #expect(store.entries(in: "release").map(\.job.name) == ["Build site", "Publish", "Check links"])
    }

    @Test func movingAJobIntoAGroupTakesItsFileAway() throws {
        writeSamples()
        let store = makeStore()
        store.reload()
        let moved = try store.move("caches", toGroup: "release")
        #expect(moved == "release/caches")
        #expect(!folder.exists("jobs/caches.yaml") && !folder.exists("trash/caches.yaml"))
        #expect(store.entry("caches") == nil)
        #expect(store.group("release")?.jobIDs.last == "release/caches")
        #expect(store.entry(moved)?.job.name == "Clean caches")
        #expect(folder.read("jobs/release.yaml")?.hasSuffix("  - id: caches\n    name: Clean caches\n    run: /c\n") == true)

        // Between groups, keeping its schedule.
        let again = try store.move("backup/dump", toGroup: "release")
        #expect(again == "release/dump")
        #expect(store.group("backup")?.jobIDs.isEmpty == true)
        #expect(folder.read("jobs/backup.yaml") == "name: Nightly backup\njobs: []\n")
        #expect(store.entry(again)?.job.schedule == .at(TimeOfDay(hour: 1, minute: 30)!, days: []))
        // Already there: nothing to do.
        #expect(try store.move(again, toGroup: "release") == again)
    }

    @Test func takingAJobOutOfItsGroupGivesItAFileOfItsOwn() throws {
        writeSamples()
        folder.write("jobs/publish.yaml", "name: Another publish\nrun: /p\n")
        let store = makeStore()
        store.reload()
        let moved = try store.removeFromGroup("release/build-site")
        #expect(moved == "build-site")
        #expect(folder.read("jobs/build-site.yaml") == "name: Build site\nrun: /build\n")
        #expect(store.group("release")?.jobIDs == ["release/check-links", "release/publish"])
        // The name of a file that is already there is not taken.
        #expect(try store.removeFromGroup("release/publish") == "publish-2")
        #expect(folder.read("jobs/publish.yaml") == "name: Another publish\nrun: /p\n")
    }

    @Test func deletingAJobInAGroupLeavesTheFileAndDeletingAGroupTrashesIt() throws {
        writeSamples()
        let store = makeStore()
        store.reload()
        try store.delete("release/check-links")
        #expect(store.group("release")?.jobIDs == ["release/build-site", "release/publish"])
        #expect(folder.exists("jobs/release.yaml") && !folder.exists("trash/release.yaml"))

        try store.deleteGroup("release")
        #expect(store.group("release") == nil && store.entries(in: "release").isEmpty)
        #expect(!folder.exists("jobs/release.yaml") && folder.exists("trash/release.yaml"))
    }

    @Test func aBrokenGroupFileKeepsEveryJobOnItsLastValidSettings() throws {
        writeSamples()
        let store = makeStore()
        store.reload()
        let good = try #require(folder.read("jobs/release.yaml"))
        folder.write("jobs/release.yaml", good.replacingOccurrences(of: "run: /check", with: "rnu: /check"))
        store.reload()
        let problem = JobFileError(line: 6, message: "Unknown key “rnu”. Did you mean “run”?")
        #expect(store.group("release")?.error == problem)
        #expect(store.group("release")?.hasValidSettings == true)
        #expect(store.entries(in: "release").map(\.error) == [problem, problem, problem])
        #expect(store.jobs.count == 6)
        // The same after a restart, from the copy kept aside.
        let restarted = makeStore()
        restarted.reload()
        #expect(restarted.group("release")?.jobIDs.count == 3 && restarted.group("release")?.error == problem)

        try store.restoreLastValid("release/publish")
        #expect(store.group("release")?.error == nil && folder.read("jobs/release.yaml") == good)
    }

    @Test func aGroupFileThatWasNeverValidShowsAsAnEmptyGroup() {
        folder.write("jobs/new.yaml", "name: New\njobs:\n  - nmae: a\n")
        let store = makeStore()
        store.reload()
        #expect(store.group("new")?.hasValidSettings == false)
        #expect(store.group("new")?.jobIDs.isEmpty == true)
        #expect(store.entries.isEmpty)
        #expect(throws: JobStoreError.self) { try store.create(in: "new") }
    }
}

/// One at a time: each test starts several scripts, and a crowd of new scripts starting at once is slow
/// enough to push other tests past their time limits.
@MainActor
@Suite(.serialized) struct GroupRunTests {
    let folder = TempFolder()

    /// Waits long enough for a few scripts in a row, each of which the system checks before its first run.
    func settled(_ condition: () -> Bool) async -> Bool {
        await eventually(timeout: 20, condition)
    }

    func makeEngine() -> Engine {
        let engine = Engine(
            locations: .init(jobs: folder.url.appendingPathComponent("jobs"), support: folder.url.appendingPathComponent("support")),
            clock: FakeClock(date("2026-12-21 09:31:00")), calendar: testCalendar()
        )
        engine.runner.useLoginShell = false
        let bin = folder.url.appendingPathComponent("trash")
        engine.jobs.trash = { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        return engine
    }

    /// A script that adds its name to a shared list, then ends as told.
    func step(_ name: String, exit code: Int = 0, sleep seconds: Double = 0) -> String {
        let log = folder.url.appendingPathComponent("order.log").path
        return folder.script("\(name).sh", "#!/bin/sh\necho \(name) >> '\(log)'\nsleep \(seconds)\nexit \(code)\n")
    }

    var order: [String] { (folder.read("order.log") ?? "").split(separator: "\n").map(String.init) }

    func writeGroup(_ jobs: [(String, String)]) {
        let lines = jobs.map { "  - name: \($0.0)\n    run: \($0.1)\n" }.joined()
        folder.write("jobs/release.yaml", "name: Release\njobs:\n\(lines)")
    }

    @Test func triggerClockAndYAML() throws {
        let job = try JobFile.decode("""
        name: Publish
        run: publish.sh
        start_triggers:
          - every: 15m
          - every: 30m
          - at: "09:00"
            days: [mon]
          - after_success: release/build
        """, id: "publish")
        #expect(try JobFile.decode(JobFile.encode(job), id: job.id) == job)
        for bad in ["  - every: 15m\n  - every: 15m", "  - after_success: x\n    at: 09:00", "  - every: 1h\nevery: 15m"] {
            #expect(throws: JobFileError.self) {
                try JobFile.decode("name: A\nrun: a\nstart_triggers:\n" + bad, id: "a")
            }
        }
        let clock = FakeClock(date("2026-12-21 08:59:00"))
        let timer = Scheduler(clock: clock, calendar: testCalendar())
        var count = 0
        timer.onDue = { _, _ in count += 1 }
        timer.setJobs([job])
        clock.advance(to: date("2026-12-21 09:30:00"))
        #expect(count == 3)
        clock.sleep(until: date("2026-12-28 10:06:00"))
        #expect(count == 4)
        #expect(timer.nextRuns[job.id] == date("2026-12-28 10:15:00"))
    }

    @Test func triggerExternalEditsAndRollback() async throws {
        let target = "name: Publish\nrun: \(step("publish"))\nstart_triggers:\n  - after_success: build\n  - every: 15m\n"
        let source = "name: Build\nrun: \(step("build"))\n"
        folder.write("jobs/publish.yaml", target)
        let engine = makeEngine()
        engine.start(watching: false)
        let jobs = engine.jobs
        #expect(jobs.problem(source: "build", target: "publish") != nil)
        folder.write("jobs/build.yaml", source + "start_triggers:\n  - after_success: publish\n")
        jobs.reload()
        #expect(jobs.problem(source: "build", target: "publish")?.contains("Circular") == true)
        #expect(engine.scheduler.nextRuns["publish"] != nil)
        engine.runNow("build")
        #expect(await settled { !engine.isRunning("build") })
        #expect(engine.runs.latest("publish") == nil)
        folder.write("jobs/build.yaml", source)
        jobs.reload()
        #expect(jobs.problem(source: "build", target: "publish") == nil)
        engine.runNow("build")
        #expect(await settled { engine.runs.latest("publish")?.status == .succeeded })
        jobs.trash = { _ in throw JobStoreError("Cannot trash") }
        #expect(throws: JobStoreError.self) { try engine.delete("build") }
        #expect(folder.read("jobs/publish.yaml") == target)
        #expect(jobs.entry("publish")?.job.startTriggers.count == 2)
    }

    @Test func triggerDeletingGroupRemovesOnlyLinkedTriggers() throws {
        writeGroup([("build", step("build")), ("test", step("test"))])
        let engine = makeEngine()
        engine.start(watching: false)
        let job = try engine.jobs.create { job in
            job.enabled = false
            job.startTriggers = [.afterSuccess(jobID: "release/build"), .afterSuccess(jobID: "release/test")]
        }
        try engine.deleteGroup("release")
        #expect(engine.jobs.entry(job.id)?.job.isManual == true)
        #expect(engine.jobs.entry(job.id)?.job.enabled == true)
    }

    @Test func triggerLinksFollowMovesAndDeletion() throws {
        writeGroup([("build", step("build")), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        let store = engine.jobs
        var publish = try #require(store.entry("release/publish")?.job)
        publish.startTriggers = [.afterSuccess(jobID: "release/build"), .every(minutes: 5)]
        try store.update(publish)
        var build = try #require(store.entry("release/build")?.job)
        build.startTriggers = [.afterSuccess(jobID: publish.id)]
        #expect(throws: JobStoreError.self) { try store.update(build) }
        let loose = try #require(try engine.removeFromGroup(build.id))
        #expect(store.entry(publish.id)?.job.startTriggers.first?.source == loose)
        _ = try engine.move(loose, toGroup: "release")
        let restarted = makeEngine()
        restarted.start(watching: false)
        #expect(restarted.jobs.entry(publish.id)?.job == publish)
        try restarted.delete(build.id)
        #expect(restarted.jobs.entry(publish.id)?.job.startTriggers == [.every(minutes: 5)])
    }

    @Test(arguments: [GroupRun.Mode.inOrder, .together])
    func triggerChainRespectsGroup(_ mode: GroupRun.Mode) async throws {
        writeGroup([("build", step("build")), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        let check = try engine.jobs.create(name: "Check") { job in
            job.run = step("check")
            job.startTriggers = [.afterSuccess(jobID: "release/build")]
        }
        var publish = try #require(engine.jobs.entry("release/publish")?.job)
        publish.startTriggers = [.afterSuccess(jobID: check.id), .afterSuccess(jobID: "release/build")]
        try engine.jobs.update(publish)
        #expect(engine.runGroup("release", mode: mode))
        #expect(await settled { engine.runner.running.isEmpty && !engine.isRunningGroup("release") })
        #expect(engine.runs.runs[publish.id]?.count == 1)
        let record = try #require(engine.runs.latest(check.id))
        #expect(record.sourceRunID == engine.runs.latest("release/build")?.id)
        #expect(record.trigger == .afterSuccess)
        let restarted = makeEngine()
        restarted.start(watching: false)
        #expect(restarted.runs.latest(check.id)?.sourceName == "build")
        #expect(restarted.runner.running.isEmpty)
    }

    @Test func triggerBusyFailurePauseAndStop() async throws {
        writeGroup([("build", step("build")), ("bad", step("bad", exit: 1)), ("slow", step("slow", sleep: 5))])
        let engine = makeEngine()
        engine.start(watching: false)
        var target = try engine.jobs.create { job in
            job.run = step("publish", sleep: 5)
            job.startTriggers = ["build","bad","slow"].map { .afterSuccess(jobID: "release/" + $0) }
        }
        engine.runNow("release/bad")
        engine.runNow("release/slow")
        engine.stop("release/slow")
        #expect(await settled { !engine.isRunning("release/bad") && !engine.isRunning("release/slow") })
        #expect(engine.runs.latest(target.id) == nil)
        target.enabled = false
        try engine.jobs.update(target)
        engine.runNow("release/build")
        #expect(await settled { !engine.isRunning("release/build") })
        #expect(engine.runs.latest(target.id) == nil)
        target.enabled = true
        try engine.jobs.update(target)
        engine.runNow("release/build", trigger: .agent)
        #expect(await settled { engine.isRunning(target.id) })
        engine.runNow("release/build")
        #expect(await settled { !engine.isRunning("release/build") })
        engine.stop(target.id)
        #expect(await settled { engine.runner.running.isEmpty })
        #expect(engine.runs.runs[target.id]?.count == 1)
    }

    @Test func runsTheJobsInOrderOneAfterAnother() async throws {
        writeGroup([("build", step("build", sleep: 0.2)), ("check", step("check")), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        #expect(engine.scheduler.nextRuns.isEmpty)

        engine.runGroup("release")
        let run = try #require(engine.groupRuns["release"])
        #expect(run.current == "release/build" && run.started == date("2026-12-21 09:31:00"))
        #expect(run.step(of: "release/build") == .current && run.step(of: "release/publish") == .waiting)
        #expect(engine.isRunning("release/build") && !engine.isRunning("release/check"))
        // Asking again while it is going changes nothing.
        engine.runGroup("release")

        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(order == ["build", "check", "publish"])
        for id in ["release/build", "release/check", "release/publish"] {
            #expect(engine.runs.runs[id]?.count == 1)
            #expect(engine.runs.latest(id)?.trigger == .group && engine.runs.latest(id)?.status == .succeeded)
        }
    }

    @Test func stopsAtTheFirstFailure() async throws {
        writeGroup([("build", step("build")), ("check", step("check", exit: 2)), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release")
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(order == ["build", "check"])
        #expect(engine.runs.latest("release/check")?.status == .failed)
        #expect(engine.runs.latest("release/publish") == nil)
    }

    @Test func aJobThatCannotStartEndsTheRunToo() async throws {
        writeGroup([("build", step("build")), ("gone", folder.url.appendingPathComponent("gone.sh").path), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release")
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(order == ["build"])
        #expect(engine.runs.latest("release/gone")?.status == .failed && engine.runs.latest("release/gone")?.trigger == .group)
    }

    @Test func stopEndsTheRunAndTheJobItHadReached() async throws {
        writeGroup([("build", step("build", sleep: 30)), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release")
        #expect(await settled { order == ["build"] })
        engine.stopGroup("release")
        #expect(await settled { !engine.isRunningGroup("release") && !engine.isRunning("release/build") })
        #expect(engine.runs.latest("release/build")?.status == .stopped)
        #expect(order == ["build"])
    }

    @Test func stoppingTheJobByItselfEndsTheRunInOrder() async throws {
        writeGroup([("build", step("build", sleep: 30)), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release")
        #expect(await settled { order == ["build"] })
        engine.stop("release/build")
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(order == ["build"])
    }

    @Test func aJobAlreadyRunningHasItsTurnAfterThatRunEnds() async throws {
        writeGroup([("build", step("build", sleep: 0.4)), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runNow("release/build")
        engine.runGroup("release")
        // The run in order waits: the job never overlaps itself.
        #expect(engine.groupRuns["release"]?.runIDs.isEmpty == true)
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(order == ["build", "build", "publish"])
        #expect(engine.runs.runs["release/build"]?.map(\.trigger) == [.group, .manual])
    }

    @Test func aJobRemovedMeanwhileIsSkipped() async throws {
        writeGroup([("build", step("build", sleep: 0.3)), ("check", step("check")), ("publish", step("publish"))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release")
        try engine.delete("release/check")
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(order == ["build", "publish"])
    }

    @Test func anEmptyOrUnknownGroupDoesNotRun() {
        folder.write("jobs/empty.yaml", "name: Empty\njobs: []\n")
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("empty")
        engine.runGroup("nowhere")
        #expect(engine.groupRuns.isEmpty)
    }

    @Test func aJobInAGroupStillRunsOnItsOwnSchedule() throws {
        let script = step("dump", sleep: 30)
        folder.write("jobs/backup.yaml", "name: Backup\njobs:\n  - name: Dump\n    run: \(script)\n    every: 15m\n  - name: Prune\n    run: \(script)\n")
        let clock = FakeClock(date("2026-12-21 09:31:00"))
        let engine = Engine(
            locations: .init(jobs: folder.url.appendingPathComponent("jobs"), support: folder.url.appendingPathComponent("support")),
            clock: clock, calendar: testCalendar()
        )
        engine.runner.useLoginShell = false
        engine.start(watching: false)
        // Only the job with a schedule is timed.
        #expect(Array(engine.scheduler.nextRuns.keys) == ["backup/dump"])
        clock.advance(to: date("2026-12-21 09:45:00"))
        #expect(engine.isRunning("backup/dump") && !engine.isRunning("backup/prune"))
        #expect(engine.runs.latest("backup/dump")?.trigger == .schedule)
        engine.shutdown()
    }

    @Test func aManualJobIsNeverPaused() {
        folder.write("jobs/caches.yaml", "name: Clean caches\nrun: /c\nenabled: false\n")
        folder.write("jobs/logs.yaml", "name: Rotate logs\nrun: /l\nat: \"23:45\"\nenabled: false\n")
        let engine = makeEngine()
        engine.start(watching: false)
        #expect(engine.status(of: "caches") == .new)
        #expect(engine.status(of: "logs") == .paused)
    }

    @Test func movingAJobKeepsItsRunHistory() async throws {
        let script = step("caches")
        folder.write("jobs/caches.yaml", "name: Clean caches\nrun: \(script)\n")
        folder.write("jobs/release.yaml", "name: Release\njobs: []\n")
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runNow("caches")
        #expect(await settled { engine.runs.latest("caches")?.status == .succeeded })
        let run = try #require(engine.runs.latest("caches"))
        let output = engine.runs.output(of: run)

        let moved = try #require(try engine.move("caches", toGroup: "release"))
        #expect(moved == "release/caches")
        #expect(engine.runs.runs["caches"] == nil)
        let carried = try #require(engine.runs.latest(moved))
        #expect(carried.id == run.id && carried.jobID == moved)
        #expect(engine.runs.output(of: carried) == output)
        #expect(folder.exists("support/runs/release/caches/\(run.id).log") && !folder.exists("support/runs/caches"))

        // The history is where a restart will look for it.
        let restarted = makeEngine()
        restarted.start(watching: false)
        #expect(restarted.runs.latest(moved)?.id == run.id)
        #expect(restarted.runs.latest(moved)?.jobID == moved)

        let back = try #require(try engine.removeFromGroup(moved))
        #expect(back == "caches" && engine.runs.latest("caches")?.id == run.id)
        #expect(engine.runs.runs[moved] == nil)
    }

    @Test func aRunningJobIsNotMoved() async throws {
        let script = step("slow", sleep: 30)
        folder.write("jobs/slow.yaml", "name: Slow\nrun: \(script)\n")
        folder.write("jobs/release.yaml", "name: Release\njobs: []\n")
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runNow("slow")
        #expect(try engine.move("slow", toGroup: "release") == nil)
        #expect(engine.jobs.entry("slow") != nil)
        engine.shutdown()
    }

    @Test func deletingAGroupRemovesItsJobsAndTheirHistory() async throws {
        writeGroup([("build", step("build")), ("publish", step("publish", sleep: 30))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release")
        #expect(await settled { engine.isRunning("release/publish") })
        try engine.deleteGroup("release")
        #expect(engine.groupRuns.isEmpty && engine.jobs.groups.isEmpty && engine.jobs.entries.isEmpty)
        #expect(engine.runs.runs.isEmpty)
        #expect(folder.exists("trash/release.yaml") && !folder.exists("support/runs/release"))
        #expect(await settled { !engine.isRunning("release/publish") })
    }

    // MARK: All together

    @Test func togetherStartsEveryJobAtOnce() async throws {
        writeGroup([("build", step("build", sleep: 0.4)), ("check", step("check", sleep: 0.4)), ("publish", step("publish", sleep: 0.4))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release", mode: .together)
        let run = try #require(engine.groupRuns["release"])
        #expect(run.mode == .together && run.current == nil && run.pending.count == 3)
        for id in ["release/build", "release/check", "release/publish"] {
            #expect(engine.isRunning(id) && run.step(of: id) == .current)
        }
        // One run at a time, of either kind.
        engine.runGroup("release")
        engine.runGroup("release", mode: .together)

        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(Set(order) == ["build", "check", "publish"] && order.count == 3)
        for id in ["release/build", "release/check", "release/publish"] {
            #expect(engine.runs.runs[id]?.count == 1)
            #expect(engine.runs.latest(id)?.trigger == .group && engine.runs.latest(id)?.status == .succeeded)
        }
    }

    @Test func togetherOneFailingDoesNotStopTheOthers() async throws {
        writeGroup([
            ("build", step("build", exit: 3)), ("gone", folder.url.appendingPathComponent("gone.sh").path),
            ("publish", step("publish", sleep: 0.6)),
        ])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release", mode: .together)
        // The one that could not be started has ended already, and is not waited for.
        let run = try #require(engine.groupRuns["release"])
        #expect(run.pending == ["release/build", "release/publish"])
        #expect(run.step(of: "release/gone") == .done && engine.runs.latest("release/gone")?.status == .failed)

        #expect(await settled { engine.runs.latest("release/build")?.status == .failed })
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(engine.runs.latest("release/publish")?.status == .succeeded)
        #expect(Set(order) == ["build", "publish"])
    }

    @Test func togetherStopEndsEveryJobItStarted() async throws {
        writeGroup([("build", step("build", sleep: 30)), ("check", step("check")), ("publish", step("publish", sleep: 30))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release", mode: .together)
        #expect(await settled { engine.runs.latest("release/check")?.status == .succeeded && order.count == 3 })
        #expect(engine.groupRuns["release"]?.pending == ["release/build", "release/publish"])
        #expect(engine.groupRuns["release"]?.step(of: "release/check") == .done)

        engine.stopGroup("release")
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(!engine.isRunning("release/build") && !engine.isRunning("release/publish"))
        #expect(engine.runs.latest("release/build")?.status == .stopped && engine.runs.latest("release/publish")?.status == .stopped)
        #expect(engine.runs.latest("release/check")?.status == .succeeded)
    }

    @Test func togetherLeavesAJobThatIsAlreadyRunningAlone() async throws {
        writeGroup([("build", step("build", sleep: 30)), ("publish", step("publish", sleep: 0.3))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runNow("release/build")
        let own = try #require(engine.runs.latest("release/build"))
        engine.runGroup("release", mode: .together)
        let run = try #require(engine.groupRuns["release"])
        #expect(run.pending == ["release/publish"] && run.step(of: "release/build") == nil)

        // It ends when the jobs it started end, whatever the other is doing, and Stop would not have touched that one.
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(engine.isRunning("release/build") && engine.runs.runs["release/build"]?.count == 1)
        #expect(engine.runs.latest("release/build")?.id == own.id && own.trigger == .manual)
        engine.shutdown()
    }

    @Test func togetherWithNothingToStartDoesNotRun() async throws {
        writeGroup([("build", step("build", sleep: 30))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runNow("release/build")
        engine.runGroup("release", mode: .together)
        #expect(!engine.isRunningGroup("release"))
        engine.shutdown()
    }

    @Test func togetherDeletingAJobMeanwhileStillEndsTheRun() async throws {
        writeGroup([("build", step("build", sleep: 30)), ("publish", step("publish", sleep: 0.3))])
        let engine = makeEngine()
        engine.start(watching: false)
        engine.runGroup("release", mode: .together)
        #expect(await settled { order.count == 2 })
        try engine.delete("release/build")
        #expect(await settled { !engine.isRunningGroup("release") })
        #expect(engine.jobs.entries(in: "release").map(\.id) == ["release/publish"])
    }

    // MARK: Notices

    @Test func sayWhenAJobMovesAndWhenJobsChange() async throws {
        folder.write("jobs/caches.yaml", "name: Caches\nrun: \(step("caches"))\n")
        folder.write("jobs/release.yaml", "name: Release\njobs: []\n")
        let engine = makeEngine()
        engine.start(watching: false)
        var notices: [String] = []
        engine.onMoved = { notices.append("moved \($0) to \($1)") }
        engine.onJobsChanged = { notices.append("changed") }

        let moved = try #require(try engine.move("caches", toGroup: "release"))
        // The move is told first, and the change once, so a listener can follow the job before it looks for it.
        #expect(notices == ["moved caches to \(moved)", "changed"])
        notices = []
        _ = try engine.removeFromGroup(moved)
        #expect(notices == ["moved \(moved) to caches", "changed"])
        notices = []
        try engine.delete("caches")
        #expect(notices == ["changed"])
    }
}

@MainActor
@Suite struct SidebarWidthTests {
    @Test func staysWithinItsLimits() {
        // As dragged, when that fits.
        #expect(AppSettings.sidebarWidth(wanted: 256, window: 1020) == 256)
        #expect(AppSettings.sidebarWidth(wanted: 300, window: 1020) == 300)
        // No wider than 40% of the window, no narrower than 200.
        #expect(AppSettings.sidebarWidth(wanted: 900, window: 1020) == 408)
        #expect(AppSettings.sidebarWidth(wanted: 900, window: 880) == 352)
        #expect(AppSettings.sidebarWidth(wanted: 40, window: 1020) == 200)
        #expect(AppSettings.sidebarWidth(wanted: 300, window: 400) == 200)
    }

    @Test func isRememberedWithTheOtherNewSettings() throws {
        let name = "scheduler-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.sidebarWidth == 256 && !settings.mcpEnabled && settings.mcpPort == 47821)
        settings.sidebarWidth = 312
        settings.mcpEnabled = true
        settings.mcpPort = 50123
        let again = AppSettings(defaults: defaults)
        #expect(again.sidebarWidth == 312 && again.mcpEnabled && again.mcpPort == 50123)
        // Nonsense in the stored values falls back to something usable.
        defaults.set(12.0, forKey: "sidebarWidth")
        defaults.set(80, forKey: "mcpPort")
        let repaired = AppSettings(defaults: defaults)
        #expect(repaired.sidebarWidth == 200 && repaired.mcpPort == 47821)
    }
}
