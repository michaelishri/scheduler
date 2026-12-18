import Foundation
import Testing
@testable import SchedulerCore

/// A throwaway folder that is removed when the test ends.
final class TempFolder {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scheduler-tests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ name: String, _ text: String) {
        let target = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: target, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) -> String? {
        try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }
}

/// Polls until `condition` holds or the time runs out.
///
/// The limit is generous on purpose. With the whole suite running, macOS can take seconds to start
/// a script that was written a moment ago, and a wait costs nothing once its condition holds.
@MainActor
func eventually(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
@Suite struct JobStoreTests {
    let folder = TempFolder()

    func makeStore() -> JobStore {
        let store = JobStore(
            directory: folder.url.appendingPathComponent("jobs"),
            cacheDirectory: folder.url.appendingPathComponent("last-valid")
        )
        // Tests must not fill the real Trash.
        let bin = folder.url.appendingPathComponent("trash")
        store.trash = { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        return store
    }

    @Test func loadsJobsSortedByName() {
        folder.write("jobs/b.yaml", "name: Zeta\nrun: /z\nevery: 5m\n")
        folder.write("jobs/a.yaml", "name: alpha\nrun: /a\nevery: 5m\n")
        folder.write("jobs/notes.txt", "not a job")
        folder.write("jobs/.hidden.yaml", "name: hidden\nrun: /h\nevery: 5m\n")
        let store = makeStore()
        store.reload()
        #expect(store.entries.map(\.id) == ["a", "b"])
        #expect(store.entries.map(\.job.name) == ["alpha", "Zeta"])
    }

    @Test func aBrokenFileKeepsTheLastValidSettings() {
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevery: 15m\n")
        let store = makeStore()
        store.reload()
        var changes = 0
        store.didChange = { changes += 1 }

        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevry: 15m\n")
        store.reload()
        let entry = store.entry("disk")
        #expect(entry?.error == JobFileError(line: 3, message: "Unknown key “evry”. Did you mean “every”?"))
        #expect(entry?.job.schedule == .every(minutes: 15))
        #expect(entry?.hasValidSettings == true)
        #expect(entry?.fileName == "disk.yaml")
        #expect(store.jobs.count == 1)
        #expect(changes == 1)

        // Unchanged file: nothing to announce.
        store.reload()
        #expect(changes == 1)

        // Fixed outside the app with a new interval: loads automatically.
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevery: 30m\n")
        store.reload()
        #expect(store.entry("disk")?.error == nil)
        #expect(store.entry("disk")?.job.schedule == .every(minutes: 30))
    }

    @Test func lastValidSettingsSurviveARestart() {
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevery: 15m\n")
        makeStore().reload()
        folder.write("jobs/disk.yaml", "this is: [not a job\n")
        let afterRestart = makeStore()
        afterRestart.reload()
        #expect(afterRestart.entry("disk")?.error != nil)
        #expect(afterRestart.entry("disk")?.hasValidSettings == true)
        #expect(afterRestart.entry("disk")?.job.schedule == .every(minutes: 15))
    }

    @Test func aFileThatWasNeverValidCannotRun() {
        folder.write("jobs/odd.yaml", "nonsense\n")
        let store = makeStore()
        store.reload()
        #expect(store.entry("odd")?.error != nil)
        #expect(store.entry("odd")?.hasValidSettings == false)
        #expect(store.jobs.isEmpty)
    }

    @Test func restoreRewritesTheFileFromTheLastValidSettings() throws {
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevery: 15m\n")
        let store = makeStore()
        store.reload()
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /d\nevry: 15m\n")
        store.reload()
        try store.restoreLastValid("disk")
        #expect(folder.read("jobs/disk.yaml") == "name: Check disk\nrun: /d\nevery: 15m\n")
        #expect(store.entry("disk")?.error == nil)
    }

    @Test func updateWritesTheFile() throws {
        let store = makeStore()
        store.reload()
        var job = try store.create(name: "Pull repositories")
        #expect(job.id == "SCH-1")
        #expect(folder.read("jobs/SCH-1.yaml") == "name: Pull repositories\nrun: \"\"\nevery: 60m\n")
        job.run = "~/scripts/pull-repos.sh"
        job.schedule = .at(TimeOfDay(hour: 2, minute: 0)!, days: [])
        try store.update(job)
        #expect(folder.read("jobs/SCH-1.yaml") == "name: Pull repositories\nrun: ~/scripts/pull-repos.sh\nat: \"02:00\"\n")
        // Reading our own write back changes nothing.
        var changes = 0
        store.didChange = { changes += 1 }
        store.reload()
        #expect(changes == 0)
    }

    @Test func newJobsAreNumberedOnFromTheHighestNumberInAnyFile() throws {
        folder.write("jobs/new-job.yaml", "name: New job\nrun: \"\"\nevery: 60m\n")
        folder.write("jobs/SCH-4.yaml", "name: Four\nrun: \"\"\n")
        folder.write("jobs/night.yaml", "name: Night\njobs:\n  - id: SCH-7\n    name: Seven\n    run: \"\"\n")
        let store = makeStore()
        store.reload()
        #expect(try store.create().id == "SCH-8")
        #expect(try store.create(in: "night").id == "night/SCH-9")
        #expect(store.entries.count == 5)
    }

    @Test func aDeletedJobsNumberIsNotGivenAgain() throws {
        let counter = folder.url.appendingPathComponent("support/last-job-number")
        func store() -> JobStore {
            let store = JobStore(
                directory: folder.url.appendingPathComponent("jobs"),
                cacheDirectory: folder.url.appendingPathComponent("last-valid"),
                counterURL: counter
            )
            store.trash = { try FileManager.default.removeItem(at: $0) }
            store.reload()
            return store
        }
        let first = store()
        #expect(try first.create().id == "SCH-1")
        #expect(try first.create().id == "SCH-2")
        try first.delete("SCH-2")
        #expect(try first.create().id == "SCH-3")
        try first.delete("SCH-3")
        // Another copy, such as the terminal version, reads the same counter.
        #expect(try store().create().id == "SCH-4")
        #expect(folder.read("support/last-job-number") == "4\n")
    }

    @Test func deleteMovesTheFileToTheTrash() throws {
        folder.write("jobs/logs.yaml", "name: Rotate logs\nrun: /l\nat: \"23:45\"\n")
        let store = makeStore()
        store.reload()
        try store.delete("logs")
        #expect(!folder.exists("jobs/logs.yaml"))
        #expect(folder.exists("trash/logs.yaml"))
        #expect(!folder.exists("last-valid/logs.yaml"))
        #expect(store.entries.isEmpty)
    }

    @Test func aFileRemovedOutsideTheAppDisappears() {
        folder.write("jobs/a.yaml", "name: a\nrun: /a\nevery: 5m\n")
        let store = makeStore()
        store.reload()
        try? FileManager.default.removeItem(at: folder.url.appendingPathComponent("jobs/a.yaml"))
        store.reload()
        #expect(store.entries.isEmpty)
    }

    @Test func watchingPicksUpOutsideEdits() async {
        let store = makeStore()
        store.reload()
        store.startWatching()
        defer { store.stopWatching() }
        // Give the event stream a moment to start before changing the folder.
        try? await Task.sleep(for: .milliseconds(300))
        folder.write("jobs/outside.yaml", "name: Made outside\nrun: /o\nevery: 5m\n")
        #expect(await eventually { store.entry("outside") != nil })
        folder.write("jobs/outside.yaml", "name: Made outside\nrun: /o\nevery: 10m\n")
        #expect(await eventually { store.entry("outside")?.job.schedule == .every(minutes: 10) })
    }
}
