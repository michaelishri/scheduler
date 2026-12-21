import Foundation
import MCP
import SchedulerCore
import Testing
@testable import SchedulerMCP

/// The tools, driven the way an agent drives them: through an MCP client talking to the server.
/// One at a time, since most of them start real scripts.
@MainActor
@Suite(.serialized) struct ToolsTests {
    let folder = Folder()

    /// A client connected to a server for `engine`, of the newest (stateless) kind unless told otherwise.
    func connect(_ engine: Engine, mode: Client.ProtocolMode = .stateless(version: Version.v2026_07_28)) async throws -> (Client, Server) {
        let server = await SchedulerTools.makeServer(engine: engine, version: "test")
        let (clientEnd, serverEnd) = InMemoryTransport.makePair()
        try await server.start(transport: serverEnd)
        let client = Client(name: "test-agent", version: "1.0", configuration: Client.Configuration(protocolMode: mode))
        try await client.connect(transport: clientEnd)
        return (client, server)
    }

    func writeSamples() {
        let ok = folder.script("ok.sh", "#!/bin/sh\necho hello from $0\necho done\n")
        let slow = folder.script("slow.sh", "#!/bin/sh\necho started\nsleep 30\n")
        folder.write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(ok)\nevery: 15m\n")
        folder.write("jobs/slow.yaml", "name: Slow one\nrun: \(slow)\n")
        folder.write(
            "jobs/backup.yaml",
            "name: Nightly backup\njobs:\n  - name: Dump database\n    run: \(ok)\n    at: \"02:00\"\n    days: [mon, fri]\n  - name: Upload\n    run: \(ok)\n")
    }

    static let names = [
        "list_jobs", "get_job", "list_runs", "get_output", "get_script", "run_job", "stop_job", "run_group", "stop_group",
        "create_job", "update_job", "delete_job", "move_job", "create_group", "update_group", "rename_group", "delete_group", "write_script",
    ]

    @Test func offersTheSameToolsToNewAndOlderClients() async throws {
        let engine = folder.makeEngine()
        for mode in [Client.ProtocolMode.stateless(version: Version.v2026_07_28), .handshake, .automatic] {
            let (client, server) = try await connect(engine, mode: mode)
            let listed = try await client.listTools()
            #expect(listed.tools.map(\.name) == Self.names, "\(mode)")
            #expect(listed.nextCursor == nil)
            let read = try #require(listed.tools.first { $0.name == "list_jobs" })
            #expect(read.annotations.readOnlyHint == true)
            let delete = try #require(listed.tools.first { $0.name == "delete_group" })
            #expect(delete.annotations.readOnlyHint == false && delete.annotations.destructiveHint == true)
            #expect(listed.tools.allSatisfy { $0.description?.isEmpty == false && Tool.isValidName($0.name) })
            await client.disconnect()
            await server.stop()
        }
    }

    @Test func aNewClientConnectsWithoutAHandshakeAndAnOlderOneWithIt() async throws {
        let engine = folder.makeEngine()
        let server = await SchedulerTools.makeServer(engine: engine, version: "1.2.3")
        let (clientEnd, serverEnd) = InMemoryTransport.makePair()
        try await server.start(transport: serverEnd)
        let client = Client(name: "test-agent", version: "1.0")
        let info = try await client.connect(transport: clientEnd)
        #expect(info.isStateless && info.protocolVersion == "2026-07-28")
        #expect(info.serverInfo?.name == "scheduler" && info.serverInfo?.version == "1.2.3")
        #expect(info.instructions?.contains("list_jobs") == true)
        await client.disconnect()
        await server.stop()

        let older = await SchedulerTools.makeServer(engine: engine, version: "1.2.3")
        let (olderClientEnd, olderServerEnd) = InMemoryTransport.makePair()
        try await older.start(transport: olderServerEnd)
        let handshake = Client(name: "older-agent", version: "1.0", configuration: .handshake)
        let olderInfo = try await handshake.connect(transport: olderClientEnd)
        #expect(!olderInfo.isStateless && olderInfo.protocolVersion == "2025-11-25")
        await handshake.disconnect()
        await older.stop()
    }

    @Test func descriptions() async throws {
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)
        let note: Value = "first\nsecond"
        let group = try await client.callTool(name: "create_group", arguments: ["name": "Notes", "description": note])
        #expect(group.at("description") == note)
        let made = try await client.callTool(name: "create_job", arguments: ["name": "Item", "description": note, "group": "notes"])
        let id = try #require(made.at("id"))
        #expect(try await client.callTool(name: "get_job", arguments: ["id": id]).at("description") == note)
        #expect(try await client.callTool(name: "update_job", arguments: ["id": id, "description": ""]).at("description") == "")
        #expect(try await client.callTool(name: "update_group", arguments: ["id": "notes", "description": "new"]).at("description") == "new")
        #expect(try await client.callTool(name: "list_jobs").at("groups.0.description") == "new")
        await client.disconnect()
        await server.stop()
    }

    @Test func seesJobsAndGroups() async throws {
        writeSamples()
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)

        let all = try await client.callTool(name: "list_jobs")
        #expect(!all.isError)
        #expect(all.at("groups.0.id") == "backup" && all.at("groups.0.name") == "Nightly backup")
        #expect(all.at("groups.0.jobs") == ["backup/dump-database", "backup/upload"])
        let ids = all.at("jobs")?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue } ?? []
        #expect(Set(ids) == ["backup/dump-database", "backup/upload", "check-disk", "slow"])
        // The same as text, for a client that reads only text.
        #expect(all.message.contains("\"id\":\"check-disk\""))

        let one = try await client.callTool(name: "list_jobs", arguments: ["group": "backup"])
        #expect(one.at("jobs")?.arrayValue?.count == 2 && one.at("groups")?.arrayValue?.count == 1)

        let disk = try await client.callTool(name: "get_job", arguments: ["id": "check-disk"])
        #expect(disk.at("name") == "Check disk space" && disk.at("status") == "not_run_yet" && disk.at("running") == false)
        #expect(disk.at("schedule.kind") == "every" && disk.at("schedule.every_minutes") == 15)
        #expect(disk.at("next_run")?.stringValue != nil && disk.at("recent_runs") == [])
        #expect(disk.at("file")?.stringValue == folder.jobs.appendingPathComponent("check-disk.yaml").path)

        let dump = try await client.callTool(name: "get_job", arguments: ["id": "backup/dump-database"])
        #expect(dump.at("group") == "backup" && dump.at("schedule.at") == "02:00" && dump.at("schedule.days") == ["mon", "fri"])
        let upload = try await client.callTool(name: "get_job", arguments: ["id": "backup/upload"])
        #expect(upload.at("schedule.kind") == "manual" && upload.at("next_run") == nil)

        await client.disconnect()
        await server.stop()
    }

    @Test func runsAJobWaitsForItAndReadsItsOutput() async throws {
        writeSamples()
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)

        let ran = try await client.callTool(name: "run_job", arguments: ["id": "check-disk", "wait_seconds": 20])
        #expect(!ran.isError, "\(ran.message)")
        #expect(ran.at("finished") == true && ran.at("run.status") == "succeeded" && ran.at("run.exit_code") == 0)
        #expect(ran.at("run.started_by") == "agent")
        #expect(ran.at("output")?.stringValue?.hasSuffix("ok.sh\ndone") == true)
        // The window shows the same run, marked as an agent's.
        #expect(engine.runs.latest("check-disk")?.trigger == .agent && engine.runs.latest("check-disk")?.status == .succeeded)

        let runs = try await client.callTool(name: "list_runs", arguments: ["id": "check-disk"])
        #expect(runs.at("runs")?.arrayValue?.count == 1 && runs.at("runs.0.id") == ran.at("run.id"))

        let last = try await client.callTool(name: "get_output", arguments: ["id": "check-disk", "tail_lines": 1])
        #expect(last.at("output") == "done" && last.at("lines_omitted") == 1)
        let runID = try #require(ran.at("run.id")?.stringValue)
        let named = try await client.callTool(name: "get_output", arguments: ["id": "check-disk", "run": .string(runID)])
        #expect(named.at("lines_omitted") == 0 && named.at("run.id") == .string(runID))

        await client.disconnect()
        await server.stop()
    }

    @Test func aFailingScriptIsAResultNotAnError() async throws {
        let bad = folder.script("bad.sh", "#!/bin/sh\necho about to fail\nexit 3\n")
        folder.write("jobs/bad.yaml", "name: Bad\nrun: \(bad)\n")
        folder.write("jobs/gone.yaml", "name: Gone\nrun: \(folder.url.path)/nowhere.sh\n")
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)

        let ran = try await client.callTool(name: "run_job", arguments: ["id": "bad", "wait_seconds": 20])
        #expect(!ran.isError && ran.at("run.status") == "failed" && ran.at("run.exit_code") == 3)
        #expect(ran.at("output") == "about to fail")
        let gone = try await client.callTool(name: "run_job", arguments: ["id": "gone"])
        #expect(!gone.isError && gone.at("finished") == true && gone.at("run.status") == "failed")
        #expect(gone.at("output")?.stringValue?.hasPrefix("Script not found") == true)

        await client.disconnect()
        await server.stop()
    }

    @Test func startsWithoutWaitingRefusesASecondRunAndStops() async throws {
        writeSamples()
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)

        let started = try await client.callTool(name: "run_job", arguments: ["id": "slow"])
        #expect(started.at("finished") == false && started.at("run.status") == "running" && started.at("output") == nil)
        #expect(engine.isRunning("slow"))
        #expect(await eventually { engine.runs.latest("slow").map { engine.runs.output(of: $0) } == "started\n" })
        let live = try await client.callTool(name: "get_output", arguments: ["id": "slow"])
        #expect(live.at("output") == "started" && live.at("run.status") == "running")

        let again = try await client.callTool(name: "run_job", arguments: ["id": "slow"])
        #expect(again.isError && again.message.contains("already running"))
        #expect(engine.runs.runs["slow"]?.count == 1)

        let stopped = try await client.callTool(name: "stop_job", arguments: ["id": "slow"])
        #expect(!stopped.isError && stopped.at("stopped") == true && stopped.at("run.status") == "stopped")
        #expect(!engine.isRunning("slow"))
        let idle = try await client.callTool(name: "stop_job", arguments: ["id": "slow"])
        #expect(idle.isError && idle.message.contains("not running"))

        await client.disconnect()
        await server.stop()
    }

    @Test func runsAGroupInOrderAndTogether() async throws {
        let log = folder.url.appendingPathComponent("order.log").path
        func step(_ name: String, sleep seconds: Double = 0, exit code: Int = 0) -> String {
            folder.script("\(name).sh", "#!/bin/sh\necho \(name) >> '\(log)'\nsleep \(seconds)\nexit \(code)\n")
        }
        folder.write(
            "jobs/release.yaml",
            "name: Release\njobs:\n  - name: build\n    run: \(step("build", sleep: 0.2))\n  - name: check\n    run: \(step("check"))\n  - name: publish\n    run: \(step("publish"))\n")
        folder.write("jobs/long.yaml", "name: Long\njobs:\n  - name: a\n    run: \(step("a", sleep: 30))\n  - name: b\n    run: \(step("b", sleep: 30))\n")
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)
        var order: [String] { (folder.read("order.log") ?? "").split(separator: "\n").map(String.init) }

        let inOrder = try await client.callTool(name: "run_group", arguments: ["id": "release", "wait_seconds": 30])
        #expect(!inOrder.isError, "\(inOrder.message)")
        #expect(inOrder.at("finished") == true && inOrder.at("group.run") == nil)
        #expect(order == ["build", "check", "publish"])
        #expect(inOrder.at("jobs.2.last_run.status") == "succeeded" && inOrder.at("jobs.2.last_run.started_by") == "group run")

        let together = try await client.callTool(name: "run_group", arguments: ["id": "long", "mode": "together"])
        #expect(together.at("finished") == false && together.at("group.run.mode") == "together")
        #expect(together.at("group.run.started_by") == "agent" && together.at("group.run.still_running") == ["long/a", "long/b"])
        #expect(engine.isRunning("long/a") && engine.isRunning("long/b") && engine.groupRuns["long"]?.byAgent == true)
        let twice = try await client.callTool(name: "run_group", arguments: ["id": "long"])
        #expect(twice.isError && twice.message.contains("already being run"))

        let stopped = try await client.callTool(name: "stop_group", arguments: ["id": "long"])
        #expect(!stopped.isError && stopped.at("stopped") == true)
        #expect(stopped.at("jobs.0.last_run.status") == "stopped" && stopped.at("jobs.1.last_run.status") == "stopped")
        #expect(!engine.isRunning("long/a") && !engine.isRunning("long/b"))

        let odd = try await client.callTool(name: "run_group", arguments: ["id": "release", "mode": "sideways"])
        #expect(odd.isError && odd.message.contains("in_order or together"))
        let idle = try await client.callTool(name: "stop_group", arguments: ["id": "release"])
        #expect(idle.isError)

        await client.disconnect()
        await server.stop()
    }

    @Test func multipleStartTriggers() async throws {
        writeSamples()
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)
        let list: Value = [["every_minutes": 15], ["at": "11:00"], ["after_success": "backup/upload"]]
        let made = try await client.callTool(name: "create_job", arguments: ["name": "Report", "start_triggers": list])
        #expect(made.at("start_triggers") == list && made.at("schedule.kind") == "multiple")
        let cycle = try await client.callTool(name: "update_job", arguments: [
            "id": "backup/upload", "start_triggers": [["after_success": "SCH-1"]]])
        #expect(cycle.isError)
        let cleared = try await client.callTool(name: "update_job", arguments: ["id": "SCH-1", "start_triggers": []])
        #expect(cleared.at("schedule.kind") == "manual")
        await client.disconnect()
        await server.stop()
    }

    @Test func createsChangesMovesAndDeletes() async throws {
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)
        let path = folder.url.appendingPathComponent("scripts/report.sh").path

        let group = try await client.callTool(name: "create_group", arguments: ["name": "Weekly reports"])
        #expect(!group.isError && group.at("id") == "weekly-reports" && group.at("jobs") == [])
        #expect(folder.read("jobs/weekly-reports.yaml") == "name: Weekly reports\njobs: []\n")

        let made = try await client.callTool(
            name: "create_job",
            arguments: ["name": "Sales report", "run": .string(path), "at": "07:30", "days": ["mon", "wed"], "group": "weekly-reports"])
        #expect(!made.isError, "\(made.message)")
        #expect(made.at("id") == "weekly-reports/SCH-1" && made.at("schedule.text") == "Mon, Wed at 07:30")
        let plain = try await client.callTool(name: "create_job", arguments: ["name": "Tidy up"])
        #expect(plain.at("id") == "SCH-2" && plain.at("schedule.kind") == "manual" && plain.at("run") == "")
        #expect(folder.read("jobs/SCH-2.yaml") == "name: Tidy up\nrun: \"\"\n")
        let withArgs = try await client.callTool(name: "update_job", arguments: ["id": "SCH-2", "args": ["--older-than", "30 days"]])
        #expect(withArgs.at("args") == ["--older-than", "30 days"])
        #expect(folder.read("jobs/SCH-2.yaml") == "name: Tidy up\nrun: \"\"\nargs: [--older-than, 30 days]\n")

        // The script: not there, written, read back, and executable.
        let none = try await client.callTool(name: "get_script", arguments: ["id": "weekly-reports/SCH-1"])
        #expect(none.at("exists") == false)
        let script = "#!/bin/sh\necho report ready\n"
        let wrote = try await client.callTool(name: "write_script", arguments: ["id": "weekly-reports/SCH-1", "text": .string(script)])
        #expect(!wrote.isError && wrote.at("created") == true && wrote.at("path") == .string(path))
        #expect(folder.read("scripts/report.sh") == script)
        #expect(FileManager.default.isExecutableFile(atPath: path))
        let read = try await client.callTool(name: "get_script", arguments: ["id": "weekly-reports/SCH-1"])
        #expect(read.at("text") == .string(script))
        let ran = try await client.callTool(name: "run_job", arguments: ["id": "weekly-reports/SCH-1", "wait_seconds": 20])
        #expect(ran.at("run.status") == "succeeded" && ran.at("output") == "report ready")
        let noPath = try await client.callTool(name: "write_script", arguments: ["id": "SCH-2", "text": "x"])
        #expect(noPath.isError && noPath.message.contains("no script path"))

        // A rename keeps the id, and so the history.
        let renamed = try await client.callTool(
            name: "update_job", arguments: ["id": "weekly-reports/SCH-1", "name": "Revenue report", "every_minutes": 30, "enabled": false])
        #expect(!renamed.isError, "\(renamed.message)")
        #expect(renamed.at("id") == "weekly-reports/SCH-1" && renamed.at("name") == "Revenue report")
        #expect(renamed.at("schedule.every_minutes") == 30 && renamed.at("enabled") == false && renamed.at("status") == "paused")
        #expect(renamed.at("last_run.status") == "succeeded")
        let manual = try await client.callTool(name: "update_job", arguments: ["id": "weekly-reports/SCH-1", "manual": true])
        #expect(manual.at("schedule.kind") == "manual")

        // Into the group at the top, then out again. The history follows both ways.
        let into = try await client.callTool(name: "move_job", arguments: ["id": "SCH-2", "group": "weekly-reports", "position": 1])
        #expect(!into.isError && into.at("id") == "weekly-reports/SCH-2")
        #expect(engine.jobs.group("weekly-reports")?.jobIDs == ["weekly-reports/SCH-2", "weekly-reports/SCH-1"])
        #expect(!folder.exists("jobs/SCH-2.yaml"))
        let down = try await client.callTool(name: "move_job", arguments: ["id": "weekly-reports/SCH-2", "position": 2])
        #expect(down.at("id") == "weekly-reports/SCH-2")
        #expect(engine.jobs.group("weekly-reports")?.jobIDs == ["weekly-reports/SCH-1", "weekly-reports/SCH-2"])
        let out = try await client.callTool(name: "move_job", arguments: ["id": "weekly-reports/SCH-1", "group": ""])
        #expect(out.at("id") == "SCH-1" && out.at("group") == nil && out.at("last_run.status") == "succeeded")
        #expect(engine.runs.runs["SCH-1"]?.count == 1 && engine.runs.runs["weekly-reports/SCH-1"] == nil)

        let group2 = try await client.callTool(name: "rename_group", arguments: ["id": "weekly-reports", "name": "Reports"])
        #expect(group2.at("id") == "weekly-reports" && group2.at("name") == "Reports")

        let deleted = try await client.callTool(name: "delete_job", arguments: ["id": "SCH-1"])
        #expect(!deleted.isError && deleted.at("deleted") == "SCH-1")
        #expect(folder.exists("trash/SCH-1.yaml") && engine.runs.runs["SCH-1"] == nil)
        // The script itself is left alone.
        #expect(folder.read("scripts/report.sh") == script)
        let gone = try await client.callTool(name: "delete_group", arguments: ["id": "weekly-reports"])
        #expect(gone.at("jobs_removed") == 1 && folder.exists("trash/weekly-reports.yaml"))
        #expect(engine.jobs.entries.isEmpty && engine.jobs.groups.isEmpty)

        await client.disconnect()
        await server.stop()
    }

    @Test func saysWhatIsWrongInWordsAnAgentCanActOn() async throws {
        writeSamples()
        let engine = folder.makeEngine()
        let (client, server) = try await connect(engine)
        func refused(_ name: String, _ arguments: [String: Value], _ words: String) async throws {
            let result = try await client.callTool(name: name, arguments: arguments)
            #expect(result.isError && result.message.contains(words), "\(name): \(result.message)")
        }
        try await refused("get_job", ["id": "nope"], "no job with the id “nope”")
        try await refused("get_job", [:], "Missing argument: id")
        try await refused("get_job", ["id": 5], "id must be a string")
        try await refused("list_jobs", ["group": "nope"], "no group with the id")
        try await refused("get_output", ["id": "check-disk"], "has not run yet")
        try await refused("get_output", ["id": "check-disk", "run": "x"], "no run with the id")
        try await refused("create_job", ["name": "  "], "name must not be empty")
        try await refused("create_job", ["name": "x", "at": "25:00"], "24-hour time")
        try await refused("create_job", ["name": "x", "at": "09:00", "every_minutes": 5], "only one of")
        try await refused("create_job", ["name": "x", "days": ["mon"]], "days only goes with at")
        try await refused("create_job", ["name": "x", "at": "09:00", "days": ["someday"]], "mon, tue")
        try await refused("create_job", ["name": "x", "every_minutes": 0], "between 1 and")
        try await refused("create_job", ["name": "x", "group": "nope"], "no group")
        try await refused("move_job", ["id": "check-disk"], "group, position or both")
        try await refused("move_job", ["id": "check-disk", "position": 1], "only applies to a job in a group")
        try await refused("move_job", ["id": "backup/upload", "position": 9], "between 1 and 2")
        // Nothing was made or changed by any of that.
        #expect(engine.jobs.entries.count == 4 && engine.jobs.group("backup")?.jobIDs == ["backup/dump-database", "backup/upload"])

        // A running job cannot be moved, as in the window.
        _ = try await client.callTool(name: "run_job", arguments: ["id": "slow"])
        try await refused("move_job", ["id": "slow", "group": "backup"], "cannot be moved")
        _ = try await client.callTool(name: "stop_job", arguments: ["id": "slow"])

        // A tool that does not exist is the client's mistake, and comes back as a protocol error.
        await #expect(throws: MCPError.self) { try await client.callTool(name: "format_disk") }

        await client.disconnect()
        await server.stop()
    }

    @Test func outputIsCutFromTheFrontToWhatFits() {
        let text = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
        #expect(SchedulerTools.tail(text, lines: 3) == ("line 8\nline 9\nline 10", 7))
        #expect(SchedulerTools.tail(text, lines: 50).omitted == 0)
        #expect(SchedulerTools.tail("", lines: 5) == ("", 0))
        let long = String(repeating: "x", count: 150_000) + "\n" + String(repeating: "y", count: 150_000) + "\n"
        let cut = SchedulerTools.tail(long, lines: 10)
        #expect(cut.text.count == 150_000 && cut.text.first == "y" && cut.omitted == 1)
    }
}
