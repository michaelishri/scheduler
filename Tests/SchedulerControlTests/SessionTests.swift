import Darwin
import Foundation
import Observation
import SchedulerCore
import Testing
@testable import SchedulerControl

/// The same things asked of a session that runs the jobs and of one connected to another copy.
@MainActor
@Suite struct SessionTests {
    let folder = Folder()
    let me = Participant(kind: OwnerLock.terminal, version: "test")

    /// A session of the kind asked for, and the session that runs the jobs behind it.
    private func make(remote: Bool) async throws -> (session: any SchedulerSession, local: LocalSession) {
        let lock = OwnerLock(support: folder.support)
        #expect(lock.acquire(as: OwnerLock.terminal))
        let local = folder.makeLocal(lock: lock)
        local.start()
        guard remote else { return (local, local) }
        let joined = try #require(try await RemoteSession.join(path: folder.access.controlSocketPath, as: me))
        return (joined, local)
    }

    @Test(arguments: [false, true])
    func managingJobsAndGroups(remote: Bool) async throws {
        let (session, local) = try await make(remote: remote)
        defer { local.close() }
        #expect(session.isOwner == !remote)
        #expect(session.owner.kind == OwnerLock.terminal && session.owner.pid == getpid())
        var heard: [String] = []
        session.onMoved = { heard.append("moved \($0) to \($1)") }
        session.onJobsChanged = { heard.append("changed") }

        var job = try await session.createJob()
        #expect(session.entries.map(\.id) == [job.id])
        #expect(heard.last == "changed")
        job.name = "Backup"
        job.run = folder.script("backup.sh", "#!/bin/sh\necho done\n")
        job.schedule = .every(minutes: 30)
        try await session.update(job)
        #expect(session.entry(job.id)?.job == job)
        #expect(session.state.nextRuns[job.id] != nil)

        let group = try #require(try await session.createGroup(name: "Nightly"))
        #expect(session.group(group)?.name == "Nightly")
        heard = []
        let inGroup = try #require(try await session.move(job.id, toGroup: group))
        #expect(inGroup == "\(group)/\(job.id)")
        // The move is heard first, then the change, so whatever followed the job has its new id by then.
        #expect(heard.first == "moved \(job.id) to \(inGroup)")
        #expect(heard.last == "changed")
        #expect(session.group(group)?.jobIDs == [inGroup])

        let second = try await session.createJob(in: group)
        #expect(session.group(group)?.jobIDs == [inGroup, second.id])
        try await session.reorder(group: group, from: 1, to: 0)
        #expect(session.group(group)?.jobIDs == [second.id, inGroup])
        try await session.renameGroup(group, to: "Every night")
        #expect(session.groups.map(\.name) == ["Every night"])

        let renamedGroup = try #require(session.groups.first?.id)
        let last = try #require(session.group(renamedGroup)?.jobIDs.last)
        let loose = try #require(try await session.removeFromGroup(last))
        #expect(session.entry(loose)?.groupID == nil)
        try await session.deleteJob(loose)
        #expect(session.entry(loose) == nil)
        try await session.deleteGroup(renamedGroup)
        #expect(session.entries.isEmpty && session.groups.isEmpty)
        // Either way it is the same engine's doing.
        #expect(local.engine.jobs.entries.isEmpty)
    }

    @Test(arguments: [false, true])
    func runningJobsAndReadingTheirOutput(remote: Bool) async throws {
        folder.job("brief", "#!/bin/sh\necho first\nsleep 0.3\necho second\n")
        folder.job("slow", "#!/bin/sh\necho waiting\nsleep 30\n")
        let quick = folder.script("quick.sh", "#!/bin/sh\necho ok\n")
        folder.write("jobs/nightly.yaml", "name: Nightly\njobs:\n  - id: one\n    name: One\n    run: \(quick)\n  - id: two\n    name: Two\n    run: \(quick)\n")
        let (session, local) = try await make(remote: remote)
        defer { local.close() }
        #expect(session.entries.map(\.id) == ["nightly/one", "nightly/two", "brief", "slow"])

        let run = try #require(try await session.run("brief"))
        #expect(run.status == .running)
        #expect(session.isRunning("brief"))
        #expect(session.latest("brief")?.id == run.id)
        // The output is read from the run's log, while it is still being written.
        let tail = LogTail(url: RunStore.logURL(support: folder.support, job: "brief", run: run.id))
        tail.start()
        #expect(await eventually { tail.text == "first\n" })
        #expect(await eventually { session.run(run.id, job: "brief")?.status == .succeeded })
        tail.finish()
        #expect(tail.text == "first\nsecond\n")
        #expect(await eventually { !session.isRunning("brief") })
        // Already running, or not there: no run, and no error.
        #expect(try await session.run("slow") != nil)
        #expect(try await session.run("slow") == nil)
        #expect(try await session.run("missing") == nil)
        try await session.stop("slow")
        #expect(await eventually { session.latest("slow")?.status == .stopped })

        #expect(try await session.runGroup("nightly", mode: .together))
        #expect(session.isRunningGroup("nightly"))
        #expect(await eventually { !session.isRunningGroup("nightly") })
        #expect(session.latest("nightly/one")?.trigger == .group)
        #expect(session.latest("nightly/two")?.status == .succeeded)
        #expect(try await !session.runGroup("missing"))
        try await session.stopGroup("nightly")
    }

    @Test(arguments: [false, true])
    func whatCannotBeDoneIsSaidInWords(remote: Bool) async throws {
        folder.job("alpha")
        let (session, local) = try await make(remote: remote)
        defer { local.close() }
        await #expect(throws: ControlError("“Gone” is no longer there.")) {
            try await session.update(Job(id: "missing", name: "Gone", run: "/bin/echo", schedule: .manual))
        }
        do {
            try await session.move("alpha", toGroup: "nowhere")
            Issue.record("Moving to a group that is not there should fail")
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
        // A file changed outside is picked up when asked.
        folder.job("beta")
        try await session.reload()
        #expect(session.entries.map(\.id) == ["alpha", "beta"])
        folder.write("jobs/beta.yaml", "name: [broken\n")
        try await session.reload()
        #expect(session.entry("beta")?.error != nil)
        try await session.restoreLastValid("beta")
        #expect(session.entry("beta")?.error == nil)
    }

    @Test(arguments: [false, true])
    func whatItShowsCanBeWatched(remote: Bool) async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let (session, local) = try await make(remote: remote)
        defer { local.close() }
        // What is watched is the state as a whole, and the run history: enough to know when to draw again.
        nonisolated(unsafe) var seen: [String] = []
        func watch() {
            seen = []
            withObservationTracking { _ = session.state } onChange: { seen.append("state") }
            withObservationTracking { _ = session.runs } onChange: { seen.append("runs") }
        }
        watch()
        try await session.run("slow")
        #expect(seen.sorted() == ["runs", "state"])
        watch()
        try await session.createJob()
        #expect(seen == ["state"])
        watch()
        try await session.reload()
        #expect(seen.isEmpty)
    }

    @Test func preferencesChangedInOneCopyReachTheOthers() async throws {
        let (_, local) = try await make(remote: false)
        defer { local.close() }
        let first = try #require(try await RemoteSession.join(path: folder.access.controlSocketPath, as: me))
        let second = try #require(try await RemoteSession.join(path: folder.access.controlSocketPath, as: me))
        var heard: [String] = []
        local.onSettingsChanged = { heard.append("owner") }
        first.onSettingsChanged = { heard.append("first") }
        second.onSettingsChanged = { heard.append("second") }
        #expect(local.participants.count == 2)

        // Whoever made the change has acted on it already and is not told.
        try await local.settingsChanged()
        #expect(await eventually { heard.sorted() == ["first", "second"] })
        heard = []
        try await first.settingsChanged()
        #expect(await eventually { heard.sorted() == ["owner", "second"] })

        var tokens = 0
        local.services.newMCPToken = { tokens += 1 }
        local.services.mcpStatus = { MCPStatus(state: tokens == 0 ? .off : .listening(port: 4242)) }
        try await second.newMCPToken()
        #expect(tokens == 1)
        try await local.newMCPToken()
        #expect(tokens == 2)
        try await second.reload()
        #expect(second.state.mcp.state == .listening(port: 4242))
        #expect(local.state.mcp.state == .listening(port: 4242))
    }

    @Test func aRemoteSessionOutlivesItsOwnerAsARecord() async throws {
        folder.job("alpha")
        let (_, local) = try await make(remote: false)
        let remote = try #require(try await RemoteSession.join(path: folder.access.controlSocketPath, as: me))
        var ended: [Leaving?] = []
        remote.onEnded = { ended.append($0) }
        try await remote.run("alpha")
        #expect(await eventually { remote.latest("alpha")?.status == .succeeded })

        local.close()
        #expect(await eventually { remote.isOver })
        #expect(ended == [.quitting])
        #expect(remote.leaving == .quitting)
        // It still shows what it last knew, and says plainly that it can do no more.
        #expect(remote.entries.map(\.id) == ["alpha"])
        #expect(remote.latest("alpha")?.status == .succeeded)
        await #expect(throws: ControlError.disconnected) { try await remote.run("alpha") }
        await #expect(throws: ControlError.disconnected) { try await local.run("alpha") }
        #expect(local.isOver)
        #expect(OwnerLock(support: folder.support).acquire(as: OwnerLock.terminal))
    }

    @Test func joiningWhenNobodyIsThereOrTheVersionsDiffer() async throws {
        #expect(try await RemoteSession.join(path: folder.access.controlSocketPath, as: me) == nil)
        let (_, local) = try await make(remote: false)
        defer { local.close() }
        do {
            _ = try await RemoteSession.join(
                path: folder.access.controlSocketPath,
                as: Participant(kind: OwnerLock.terminal, version: "old", protocolVersion: ControlProtocol.version + 1)
            )
            Issue.record("A different version should be turned away")
        } catch {
            #expect(error.localizedDescription.contains("different versions"))
        }
        #expect(local.participants.isEmpty)
    }

    /// Changes made while a copy is joining are not lost and not applied out of order.
    @Test func joiningInTheMiddleOfChanges() async throws {
        let quick = folder.script("quick.sh", "#!/bin/sh\necho ok\n")
        for index in 0..<6 { folder.write("jobs/job-\(index).yaml", "name: Job \(index)\nrun: \(quick)\n") }
        let (_, local) = try await make(remote: false)
        defer { local.close() }
        let path = folder.access.controlSocketPath, me = me
        for round in 0..<8 {
            async let joining = RemoteSession.join(path: path, as: me)
            for index in 0..<6 { local.engine.runNow("job-\(index)") }
            _ = try local.engine.jobs.create(name: "Made during join \(round)")
            let remote = try #require(try await joining)
            #expect(await eventually { local.engine.isIdle })
            #expect(await eventually { remote.state == local.state && remote.runs == local.runs })
            remote.close()
        }
    }
}
