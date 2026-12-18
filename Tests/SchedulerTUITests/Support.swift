import Darwin
import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// A throwaway folder with a jobs folder, a support folder and scripts, removed when the test ends.
final class Folder: @unchecked Sendable {
    let url: URL
    let defaultsName: String

    init() {
        // Short, because a socket's path has to fit in about a hundred bytes.
        url = URL(fileURLWithPath: "/private/tmp/sched-tui-\(UUID().uuidString.prefix(8))")
        // A store named by a path keeps its file there, so it goes when the folder does and
        // nothing is left in ~/Library/Preferences.
        defaultsName = url.appendingPathComponent("prefs").path
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var jobs: URL { url.appendingPathComponent("jobs") }
    var support: URL { url.appendingPathComponent("support") }
    var locations: Engine.Locations { .init(jobs: jobs, support: support) }

    func write(_ name: String, _ text: String) {
        let target = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: target, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path) }

    /// Writes an executable script and returns its path.
    @discardableResult
    func script(_ name: String, _ body: String) -> String {
        write(name, body)
        let path = url.appendingPathComponent(name).path
        chmod(path, 0o755)
        return path
    }

    /// A job on its own that runs `body`.
    func job(_ id: String, _ body: String = "#!/bin/sh\necho hello\n") {
        let path = script("\(id).sh", body)
        write("jobs/\(id).yaml", "name: \(id)\nrun: \(path)\n")
    }

    /// A terminal copy on this folder: a keeper and the model on top of it, with preferences of its own
    /// instance but the same store, as two real copies have.
    @MainActor
    func makeModel() -> TUIModel {
        let support = support, jobs = jobs, trash = url.appendingPathComponent("trash")
        let path = MCPAccess(support: support).controlSocketPath
        let me = Participant(kind: OwnerLock.terminal, version: "test")
        let keeper = SessionKeeper(lock: OwnerLock(support: support), path: path, me: me) { lock in
            let engine = Engine(locations: .init(jobs: jobs, support: support))
            engine.runner.useLoginShell = false
            engine.runner.killGrace = 1
            engine.jobs.trash = { url in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            }
            let local = LocalSession(engine: engine, lock: lock, me: me, controlPath: path)
            local.watchesFolder = false
            return local
        }
        keeper.retryEvery = .milliseconds(20)
        return TUIModel(keeper: keeper, settings: AppSettings(defaults: UserDefaults(suiteName: defaultsName)!), locations: locations)
    }
}

/// Polls until `condition` holds or the time runs out.
@MainActor
func eventually(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

extension Folder {
    /// The jobs the app's gallery shows: three groups and three jobs on their own, with a few runs
    /// behind them. The last run of "Prune old backups" failed.
    @MainActor
    func sample(now: Date = Date()) {
        func member(_ name: String, _ file: String, _ schedule: String = "") -> String {
            "  - name: \(name)\n    run: \(url.path)/scripts/\(file).sh\n" + schedule.split(separator: "\n").map { "    \($0)\n" }.joined()
        }
        script("scripts/renew-certs.sh", "#!/bin/sh\necho 'Checking 3 certificates…'\necho 'example.test: 61 days left, skipping'\necho 'Waiting for the DNS record to appear…'\nsleep 600\n")
        for name in ["reload-proxy", "dump-databases", "backup-photos", "sync-to-nas", "build-site", "check-links", "publish-site", "check-disk", "pull-repos", "clean-caches"] {
            script("scripts/\(name).sh", "#!/bin/sh\necho '\(name) done'\n")
        }
        script("scripts/prune-backups.sh", "#!/bin/sh\necho 'Reading the snapshot list…'\necho 'nas.example.test: connection refused' >&2\nexit 1\n")
        write("jobs/nightly-backup.yaml", "name: Nightly backup\njobs:\n"
            + member("Dump databases", "dump-databases", "at: \"01:30\"")
            + member("Back up photos", "backup-photos", "at: \"02:00\"")
            + member("Sync to NAS", "sync-to-nas", "at: \"02:30\"")
            + member("Prune old backups", "prune-backups", "at: \"03:00\""))
        write("jobs/certificates.yaml", "name: Certificates\njobs:\n"
            + member("Renew certificates", "renew-certs", "at: \"09:30\"\ndays: [mon]")
            + member("Reload proxy", "reload-proxy", "at: \"09:45\"\ndays: [mon]"))
        write("jobs/website-release.yaml", "name: Website release\njobs:\n"
            + member("Build site", "build-site") + member("Check links", "check-links") + member("Publish", "publish-site"))
        write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(url.path)/scripts/check-disk.sh\nevery: 15m\n")
        write("jobs/pull-repos.yaml", "name: Pull repositories\nrun: \(url.path)/scripts/pull-repos.sh\nevery: 30m\n")
        write("jobs/clean-caches.yaml", "name: Clean caches\nrun: \(url.path)/scripts/clean-caches.sh\n")

        let store = RunStore(root: RunStore.root(support: support))
        func add(_ job: String, daysAgo: Int, seconds: Double, _ output: String, failed: Bool = false, trigger: RunTrigger = .schedule) {
            let start = now.addingTimeInterval(-Double(daysAgo) * 86400 - 3600)
            let run = store.begin(jobID: job, trigger: trigger, at: start)
            store.append(run.id, text: output)
            store.finish(run.id, status: failed ? .failed : .succeeded, exitCode: failed ? 1 : 0, signal: nil, at: start.addingTimeInterval(seconds))
        }
        for days in [28, 21, 14, 7] {
            add("certificates/renew-certificates", daysAgo: days, seconds: days == 7 ? 123 : 4, "Checking 3 certificates…\nexample.test: 68 days left, skipping\n")
            add("certificates/reload-proxy", daysAgo: days, seconds: 1, "Reloaded\n")
        }
        for days in [3, 2, 1, 0] {
            add("nightly-backup/dump-databases", daysAgo: days, seconds: 41, "Dumped 4 databases\n")
            add("nightly-backup/back-up-photos", daysAgo: days, seconds: 372, "Copied 212 photos\n")
            add("nightly-backup/sync-to-nas", daysAgo: days, seconds: 182, "Synced\n")
            add("nightly-backup/prune-old-backups", daysAgo: days, seconds: 18, days == 0 ? "Reading the snapshot list…\nnas.example.test: connection refused\n" : "Removed 2 snapshots\n", failed: days == 0)
        }
        // Many lines, some long and some wide, for scrolling and wrapping.
        let long = (1...60).map { "line \($0) " + String(repeating: "x", count: $0 % 7 == 0 ? 150 : 10) }.joined(separator: "\n") + "\n日本語の行\n"
        for days in [4, 3, 2, 1, 0, 0, 0] { add("check-disk", daysAgo: days, seconds: 2, days == 0 ? long : "/: 61% used\n") }
        add("clean-caches", daysAgo: 5, seconds: 14, "Freed 1.2 GB\n", trigger: .manual)
    }

    /// The screens on a model of this folder, once it has the jobs.
    @MainActor
    func makeApp() async -> TUIApp {
        let model = makeModel()
        model.keeper.start()
        _ = await eventually { model.session != nil && model.shown != nil }
        return TUIApp(model: model, palette: .dark)
    }
}

extension TUIApp {
    func press(_ keys: KeyPress...) {
        for key in keys { handle(.key(key)) }
    }

    func type(_ text: String) {
        for character in text { handle(.key(KeyPress(.character(character)))) }
    }

    /// Presses the mouse button on the first cell of some text on screen.
    @discardableResult
    func click(_ text: String, in frame: Frame, offset: Int = 0) -> Bool {
        guard let at = frame.find(text) else { return false }
        handle(.mouse(Mouse(.press, .left, at: Point(at.x + offset, at.y))))
        handle(.mouse(Mouse(.release, .left, at: Point(at.x + offset, at.y))))
        return true
    }
}
