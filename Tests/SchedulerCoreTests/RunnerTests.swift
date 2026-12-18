import Darwin
import Foundation
import Testing
@testable import SchedulerCore

extension TempFolder {
    /// Writes a script and returns its path.
    @discardableResult
    func script(_ name: String, _ body: String, executable: Bool = true) -> String {
        write(name, body)
        let path = url.appendingPathComponent(name).path
        if executable { chmod(path, 0o755) }
        return path
    }
}

func resolvedPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

func processExists(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

@MainActor
@Suite struct RunnerTests {
    let folder = TempFolder()

    func makeRunner() -> (JobRunner, RunStore) {
        let store = RunStore(root: folder.url.appendingPathComponent("runs"))
        let runner = JobRunner(store: store)
        // Run scripts directly so the tests do not depend on anyone's shell profile.
        runner.useLoginShell = false
        return (runner, store)
    }

    func job(_ id: String, _ path: String) -> Job {
        Job(id: id, name: id, run: path, schedule: .every(minutes: 5))
    }

    @Test func capturesOutputInOrderAndSucceeds() async throws {
        let (runner, store) = makeRunner()
        let path = folder.script("ok.sh", "#!/bin/sh\necho one\necho two 1>&2\necho three\nprintf 'héllo ✓\\n'\n")
        let record = try #require(runner.start(job("ok", path), trigger: .manual))
        #expect(record.status == .running)
        #expect(runner.isRunning("ok"))
        #expect(await eventually { !runner.isRunning("ok") })
        let finished = try #require(store.latest("ok"))
        #expect(finished.status == .succeeded)
        #expect(finished.exitCode == 0)
        #expect(finished.trigger == .manual)
        #expect(finished.end != nil)
        #expect(store.output(of: finished) == "one\ntwo\nthree\nhéllo ✓\n")
        #expect(folder.read("runs/ok/\(finished.id).log") == "one\ntwo\nthree\nhéllo ✓\n")
    }

    @Test func argumentsReachTheScriptAsTheyAre() async throws {
        let (runner, store) = makeRunner()
        let path = folder.script("args.sh", "#!/bin/sh\nfor a in \"$@\"; do echo \"[$a]\"; done\n")
        var withArgs = job("args", path)
        withArgs.arguments = ["one", "two words", "$HOME", ""]
        try #require(runner.start(withArgs, trigger: .manual))
        #expect(await eventually { !runner.isRunning("args") })
        #expect(store.output(of: try #require(store.latest("args"))) == "[one]\n[two words]\n[$HOME]\n[]\n")
        #expect(
            ScriptCommand.make(script: URL(fileURLWithPath: path), arguments: ["a b"], loginShell: true, shell: "/bin/bash").arguments
                == ["-l", "-c", "exec \"$@\"", "scheduler", path, "a b"]
        )
    }

    @Test func outputIsVisibleWhileTheScriptIsStillRunning() async throws {
        let (runner, store) = makeRunner()
        let path = folder.script("slow.sh", "#!/bin/sh\necho started\nsleep 30\necho never\n")
        let record = try #require(runner.start(job("slow", path), trigger: .schedule))
        #expect(await eventually { store.liveOutput[record.id] == "started\n" })
        #expect(runner.isRunning("slow"))
        #expect(store.output(of: record) == "started\n")
        runner.stop("slow")
        #expect(await eventually { !runner.isRunning("slow") })
        #expect(store.latest("slow")?.status == .stopped)
        #expect(store.output(of: try #require(store.latest("slow"))) == "started\n")
    }

    @Test func aNonZeroExitIsAFailure() async throws {
        let (runner, store) = makeRunner()
        let path = folder.script("bad.sh", "#!/bin/sh\necho 'error: challenge failed' 1>&2\nexit 3\n")
        runner.start(job("bad", path), trigger: .schedule)
        #expect(await eventually { !runner.isRunning("bad") })
        let record = try #require(store.latest("bad"))
        #expect(record.status == .failed)
        #expect(record.exitCode == 3)
        #expect(store.output(of: record) == "error: challenge failed\n")
    }

    @Test func stopEndsTheScriptAndEverythingItStarted() async throws {
        let (runner, store) = makeRunner()
        let pidFile = folder.url.appendingPathComponent("child.pid").path
        // The child ignores the polite signal, so only the follow-up kill can end it.
        let path = folder.script("tree.sh", "#!/bin/sh\n(trap '' TERM; echo $$ > /dev/null; sleep 60) &\necho $! > '\(pidFile)'\necho waiting\nwait\n")
        runner.killGrace = 0.3
        let record = try #require(runner.start(job("tree", path), trigger: .manual))
        #expect(await eventually { store.liveOutput[record.id] == "waiting\n" })
        let childPID = pid_t(try #require(Int32((folder.read("child.pid") ?? "").trimmingCharacters(in: .whitespacesAndNewlines))))
        #expect(processExists(childPID))

        runner.stop("tree")
        #expect(await eventually { !runner.isRunning("tree") })
        #expect(store.latest("tree")?.status == .stopped)
        #expect(await eventually { !processExists(childPID) })
    }

    @Test func aMissingScriptIsRecordedAsAFailedRun() throws {
        let (runner, store) = makeRunner()
        let record = try #require(runner.start(job("gone", folder.url.appendingPathComponent("nope.sh").path), trigger: .schedule))
        #expect(record.status == .failed)
        #expect(!runner.isRunning("gone"))
        #expect(store.output(of: record).hasPrefix("Script not found: "))
        #expect(store.latest("gone")?.end != nil)
    }

    @Test func scriptsThatAreNotExecutableStillRun() async throws {
        let (runner, store) = makeRunner()
        let withInterpreter = folder.script("plain.sh", "#!/bin/sh\necho via interpreter\n", executable: false)
        let bare = folder.script("bare.sh", "echo via sh\n", executable: false)
        let noShebang = folder.script("noshebang.sh", "echo executable without shebang\n")
        runner.start(job("a", withInterpreter), trigger: .manual)
        runner.start(job("b", bare), trigger: .manual)
        runner.start(job("c", noShebang), trigger: .manual)
        #expect(await eventually { runner.running.isEmpty })
        #expect(store.output(of: try #require(store.latest("a"))) == "via interpreter\n")
        #expect(store.output(of: try #require(store.latest("b"))) == "via sh\n")
        #expect(store.output(of: try #require(store.latest("c"))) == "executable without shebang\n")
        #expect(store.latest("c")?.status == .succeeded)
    }

    @Test func aBackgroundProcessHoldingTheOutputOpenDoesNotKeepTheRunAlive() async throws {
        let (runner, store) = makeRunner()
        let pidFile = folder.url.appendingPathComponent("daemon.pid").path
        // What the script leaves behind outlasts every wait here, so only the script's own end can
        // end the run.
        let path = folder.script("daemon.sh", "#!/bin/sh\nsleep 120 &\necho $! > '\(pidFile)'\necho launched\n")
        runner.start(job("daemon", path), trigger: .manual)
        #expect(await eventually { !runner.isRunning("daemon") })
        let left = pid_t(try #require(Int32((folder.read("daemon.pid") ?? "").trimmingCharacters(in: .whitespacesAndNewlines))))
        // It was still there, holding the output open, when the run ended.
        #expect(processExists(left))
        kill(left, SIGKILL)
        let record = try #require(store.latest("daemon"))
        #expect(record.status == .succeeded)
        #expect(store.output(of: record) == "launched\n")
    }

    @Test func aJobCannotRunTwiceAtOnce() async throws {
        let (runner, store) = makeRunner()
        let path = folder.script("slow.sh", "#!/bin/sh\nsleep 30\n")
        #expect(runner.start(job("slow", path), trigger: .manual) != nil)
        #expect(runner.start(job("slow", path), trigger: .schedule) == nil)
        #expect(store.runs["slow"]?.count == 1)
        runner.stop("slow")
        #expect(await eventually { !runner.isRunning("slow") })
    }

    @Test func theScriptRunsInItsOwnFolder() async throws {
        let (runner, store) = makeRunner()
        let path = folder.script("nested/where.sh", "#!/bin/sh\npwd\n")
        runner.start(job("where", path), trigger: .manual)
        #expect(await eventually { !runner.isRunning("where") })
        // Temp folders have two spellings (/var and /private/var), so compare the resolved paths.
        let printed = store.output(of: try #require(store.latest("where"))).trimmingCharacters(in: .newlines)
        #expect(!printed.isEmpty)
        #expect(resolvedPath(printed) == resolvedPath(folder.url.appendingPathComponent("nested").path))
    }

    @Test func loginShellCommandLine() {
        let path = folder.script("my script.sh", "#!/bin/sh\n")
        let command = ScriptCommand.make(script: URL(fileURLWithPath: path), loginShell: true, shell: "/bin/bash")
        #expect(command == .init(executable: "/bin/bash", arguments: ["-l", "-c", "exec \"$@\"", "scheduler", path]))
        // A shell that does not take these options is swapped for zsh.
        #expect(ScriptCommand.make(script: URL(fileURLWithPath: path), loginShell: true, shell: "/opt/homebrew/bin/fish").executable == "/bin/zsh")
        let python = folder.script("tool.py", "#!/usr/bin/env python3\nprint('x')\n", executable: false)
        #expect(ScriptCommand.make(script: URL(fileURLWithPath: python), loginShell: false) == .init(executable: "/usr/bin/env", arguments: ["python3", python]))
    }

    @Test func commandLinesForEachKindOfFile() {
        let withLine = folder.script("a.sh", "#!/bin/sh\necho\n")
        let withLineNotExecutable = folder.script("b.py", "#!/usr/bin/env python3\nprint()\n", executable: false)
        let bareExecutable = folder.script("c.sh", "echo\n")
        let bare = folder.script("d.sh", "echo\n", executable: false)
        #expect(ScriptCommand.directArguments(URL(fileURLWithPath: withLine)) == [withLine])
        #expect(ScriptCommand.directArguments(URL(fileURLWithPath: withLineNotExecutable)) == ["/usr/bin/env", "python3", withLineNotExecutable])
        #expect(ScriptCommand.directArguments(URL(fileURLWithPath: bareExecutable)) == ["/bin/sh", bareExecutable])
        #expect(ScriptCommand.directArguments(URL(fileURLWithPath: bare)) == ["/bin/sh", bare])
        // A compiled program runs as itself.
        #expect(ScriptCommand.directArguments(URL(fileURLWithPath: "/bin/echo")) == ["/bin/echo"])
    }

    @Test func quittingLeavesNothingRunning() async throws {
        let (runner, store) = makeRunner()
        let pidFile = folder.url.appendingPathComponent("stubborn.pid").path
        // Ignores the polite signal, and so does its child.
        let path = folder.script("stubborn.sh", "#!/bin/sh\ntrap '' TERM\n(trap '' TERM; sleep 60) &\necho $! > '\(pidFile)'\necho up\nwait\n")
        let record = try #require(runner.start(job("stubborn", path), trigger: .manual))
        #expect(await eventually { store.liveOutput[record.id] == "up\n" })
        let child = pid_t(try #require(Int32((folder.read("stubborn.pid") ?? "").trimmingCharacters(in: .whitespacesAndNewlines))))

        runner.shutdown(grace: 0.3)
        #expect(!runner.isRunning("stubborn"))
        #expect(store.latest("stubborn")?.status == .stopped)
        #expect(await eventually { !processExists(child) })
    }

    @Test func runsThroughALoginShell() async throws {
        let store = RunStore(root: folder.url.appendingPathComponent("runs"))
        let runner = JobRunner(store: store)
        let path = folder.script("has space/hello.sh", "#!/bin/sh\necho \"args=$#\"\n")
        runner.start(job("login", path), trigger: .manual)
        #expect(await eventually(timeout: 15) { !runner.isRunning("login") })
        let record = try #require(store.latest("login"))
        #expect(record.status == .succeeded)
        // A profile may print things of its own first; the script's line must be there.
        #expect(store.output(of: record).contains("args=0\n"))
    }
}

@MainActor
@Suite struct RunStoreTests {
    let folder = TempFolder()

    @Test func jobsStartedAtTheSameInstantKeepTheirOutputApart() {
        let root = folder.url.appendingPathComponent("runs")
        let store = RunStore(root: root)
        let at = date("2026-12-17 14:15:00")
        let a = store.begin(jobID: "a", trigger: .schedule, at: at)
        let b = store.begin(jobID: "b", trigger: .schedule, at: at)
        #expect(a.id != b.id)
        store.append(a.id, text: "from a\n")
        store.append(b.id, text: "from b\n")
        #expect(store.output(of: a) == "from a\n")
        #expect(store.output(of: b) == "from b\n")
        store.finish(a.id, status: .succeeded, exitCode: 0, signal: nil, at: at.addingTimeInterval(1))
        #expect(store.liveOutput[b.id] == "from b\n")
        store.finish(b.id, status: .failed, exitCode: 2, signal: nil, at: at.addingTimeInterval(1))
        #expect(store.latest("a").map { store.output(of: $0) } == "from a\n")
        #expect(store.latest("b").map { store.output(of: $0) } == "from b\n")
        #expect(store.latest("a")?.status == .succeeded)
        #expect(store.latest("b")?.status == .failed)
    }

    @Test func historySurvivesARestartAndAnInterruptedRunIsClosed() {
        let root = folder.url.appendingPathComponent("runs")
        let store = RunStore(root: root)
        let done = store.begin(jobID: "disk", trigger: .schedule, at: date("2026-12-17 14:15:00"))
        store.append(done.id, text: "OK\n")
        store.finish(done.id, status: .succeeded, exitCode: 0, signal: nil, at: date("2026-12-17 14:15:01"))
        let interrupted = store.begin(jobID: "disk", trigger: .manual, at: date("2026-12-17 14:30:00"))
        store.append(interrupted.id, text: "half\n")

        let reopened = RunStore(root: root)
        reopened.load()
        let runs = reopened.runs["disk"] ?? []
        #expect(runs.map(\.id) == [interrupted.id, done.id])
        #expect(runs.map(\.status) == [.failed, .succeeded])
        #expect(runs.last?.duration == 1)
        #expect(reopened.output(of: runs[1]) == "OK\n")
        #expect(reopened.output(of: runs[0]) == "half\n")
    }

    @Test func keepsOnlyTheNewestRuns() {
        let store = RunStore(root: folder.url.appendingPathComponent("runs"))
        store.keepPerJob = 3
        var ids: [String] = []
        for minute in 0..<5 {
            let start = date("2026-12-17 14:0\(minute):00")
            let run = store.begin(jobID: "disk", trigger: .schedule, at: start)
            store.finish(run.id, status: .succeeded, exitCode: 0, signal: nil, at: start.addingTimeInterval(1))
            ids.append(run.id)
        }
        #expect(store.runs["disk"]?.map(\.id) == Array(ids.reversed().prefix(3)))
        #expect(!folder.exists("runs/disk/\(ids[0]).json"))
        #expect(!folder.exists("runs/disk/\(ids[0]).log"))
        #expect(folder.exists("runs/disk/\(ids[4]).json"))
    }

    @Test func outputIsCutOffAtTheLimit() {
        let store = RunStore(root: folder.url.appendingPathComponent("runs"))
        store.outputLimit = 10
        let run = store.begin(jobID: "noisy", trigger: .manual, at: date("2026-12-17 14:00:00"))
        store.append(run.id, text: "12345678")
        store.append(run.id, text: "90ABCDEF")
        store.append(run.id, text: "more")
        store.finish(run.id, status: .succeeded, exitCode: 0, signal: nil, at: date("2026-12-17 14:00:01"))
        let finished = store.latest("noisy")
        #expect(finished?.truncated == true)
        #expect(store.output(of: finished!) == "1234567890\n[Output cut off at 10 bytes]\n")
        #expect(folder.read("runs/noisy/\(run.id).log") == "1234567890\n[Output cut off at 10 bytes]\n")
    }

    @Test func twoRunsInTheSameMillisecondGetDifferentIds() {
        let store = RunStore(root: folder.url.appendingPathComponent("runs"))
        let start = date("2026-12-17 14:00:00")
        let first = store.begin(jobID: "a", trigger: .manual, at: start)
        store.finish(first.id, status: .succeeded, exitCode: 0, signal: nil, at: start)
        let second = store.begin(jobID: "a", trigger: .manual, at: start)
        #expect(first.id != second.id)
    }

    @Test func charactersSplitAcrossChunksArePutBackTogether() {
        var chunker = UTF8Chunker()
        let bytes = Array("a✓é😀b".utf8)
        var text = ""
        for byte in bytes { text += chunker.decode(Data([byte])) }
        text += chunker.flush()
        #expect(text == "a✓é😀b")
    }
}

@MainActor
@Suite struct EngineTests {
    let folder = TempFolder()
    let calendar = testCalendar()

    func makeEngine(_ clock: FakeClock) -> Engine {
        let engine = Engine(
            locations: .init(jobs: folder.url.appendingPathComponent("jobs"), support: folder.url.appendingPathComponent("support")),
            clock: clock, calendar: calendar
        )
        engine.runner.useLoginShell = false
        let bin = folder.url.appendingPathComponent("trash")
        engine.jobs.trash = { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        return engine
    }

    @Test func aScheduledJobRunsAtItsTimeAndNeverOverlapsItself() async throws {
        let slow = folder.script("slow.sh", "#!/bin/sh\necho tick\nsleep 30\n")
        folder.write("jobs/slow.yaml", "name: Slow\nrun: \(slow)\nevery: 15m\n")
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let engine = makeEngine(clock)
        engine.start(watching: false)
        #expect(engine.status(of: "slow") == .new)

        clock.advance(to: date("2026-12-17 14:45:00"))
        #expect(engine.isRunning("slow"))
        #expect(engine.status(of: "slow") == .running)
        #expect(engine.runs.latest("slow")?.trigger == .schedule)

        // Still running at the next two times: both are skipped.
        clock.advance(to: date("2026-12-17 15:15:00"))
        #expect(engine.runs.runs["slow"]?.count == 1)
        engine.runNow("slow")
        #expect(engine.runs.runs["slow"]?.count == 1)

        engine.stop("slow")
        #expect(await eventually { !engine.isRunning("slow") })
        #expect(engine.status(of: "slow") == .stopped)

        // Free again: the next time runs.
        clock.advance(to: date("2026-12-17 15:30:00"))
        #expect(engine.runs.runs["slow"]?.count == 2)
        engine.shutdown()
        #expect(engine.runs.latest("slow")?.status == .stopped)
    }

    @Test func editingAJobFileReschedulesIt() throws {
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /bin/echo\nevery: 15m\n")
        let clock = FakeClock(date("2026-12-17 14:39:00"))
        let engine = makeEngine(clock)
        engine.start(watching: false)
        #expect(engine.scheduler.nextRuns["disk"] == date("2026-12-17 14:45:00"))

        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /bin/echo\nat: \"23:45\"\n")
        engine.jobs.reload()
        #expect(engine.scheduler.nextRuns["disk"] == date("2026-12-17 23:45:00"))

        // A broken file keeps the last valid schedule and shows as a file error.
        folder.write("jobs/disk.yaml", "name: Check disk\nrun: /bin/echo\natt: \"23:45\"\n")
        engine.jobs.reload()
        #expect(engine.status(of: "disk") == .fileError)
        #expect(engine.scheduler.nextRuns["disk"] == date("2026-12-17 23:45:00"))

        var job = try #require(engine.jobs.entry("disk")?.job)
        job.enabled = false
        try engine.jobs.update(job)
        #expect(engine.status(of: "disk") == .paused)
        #expect(engine.scheduler.nextRuns["disk"] == nil)
    }

    @Test func deletingARunningJobLeavesNoHistoryBehind() async throws {
        let slow = folder.script("slow.sh", "#!/bin/sh\necho tick\nsleep 30\n")
        folder.write("jobs/slow.yaml", "name: Slow\nrun: \(slow)\nevery: 15m\n")
        let engine = makeEngine(FakeClock(date("2026-12-17 14:39:00")))
        engine.start(watching: false)
        engine.runNow("slow")
        #expect(await eventually { engine.runs.latest("slow").map { engine.runs.output(of: $0) } == "tick\n" })

        try engine.delete("slow")
        #expect(engine.runs.runs["slow"] == nil)
        #expect(await eventually { !engine.isRunning("slow") })
        // The run ending afterwards must not bring its record back.
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!folder.exists("support/runs/slow"))
        #expect(engine.runs.runs["slow"] == nil)
    }

    @Test func deletingAJobRemovesItsFileAndHistory() async throws {
        let ok = folder.script("ok.sh", "#!/bin/sh\necho done\n")
        folder.write("jobs/ok.yaml", "name: OK\nrun: \(ok)\nevery: 15m\n")
        let engine = makeEngine(FakeClock(date("2026-12-17 14:39:00")))
        engine.start(watching: false)
        engine.runNow("ok")
        #expect(await eventually { !engine.isRunning("ok") })
        #expect(engine.status(of: "ok") == .succeeded)
        let run = try #require(engine.runs.latest("ok"))
        #expect(folder.exists("support/runs/ok/\(run.id).log"))

        try engine.delete("ok")
        #expect(engine.jobs.entries.isEmpty)
        #expect(folder.exists("trash/ok.yaml"))
        #expect(!folder.exists("support/runs/ok"))
        #expect(engine.scheduler.nextRuns.isEmpty)
        // The script itself is not touched.
        #expect(folder.exists("ok.sh"))
    }
}
