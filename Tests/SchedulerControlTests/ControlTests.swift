import Darwin
import Foundation
import SchedulerCore
import Testing
@testable import SchedulerControl

/// An owner and its clients, talking over a real socket.
@MainActor
@Suite struct ControlTests {
    let folder = Folder()

    @Test func joiningTellsEverything() async throws {
        folder.job("alpha")
        folder.write("jobs/nightly.yaml", "name: Nightly\njobs:\n  - id: one\n    name: One\n    run: /bin/echo\n")
        let owner = try Owner(folder, kind: OwnerLock.app)
        defer { owner.stop() }
        #expect(owner.engine.runNow("alpha") != nil)
        #expect(await eventually { owner.engine.runs.latest("alpha")?.status == .succeeded })

        let mirror = try #require(Mirror(folder))
        let welcome = try await mirror.join()
        #expect(welcome.owner.kind == OwnerLock.app)
        #expect(welcome.owner.pid == getpid())
        #expect(welcome.state.entries == owner.engine.jobs.entries)
        #expect(welcome.state.entries.map(\.id) == ["nightly/one", "alpha"])
        #expect(welcome.state.groups == owner.engine.jobs.groups)
        #expect(welcome.state.running.isEmpty)
        #expect(welcome.runs == owner.engine.runs.runs)
        #expect(welcome.runs["alpha"]?.first?.status == .succeeded)
        #expect(owner.server.participants.map(\.kind) == [OwnerLock.terminal])
    }

    @Test func aRunIsHeardByEveryClient() async throws {
        folder.job("alpha", "#!/bin/sh\necho started\nsleep 0.3\necho ended\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let first = try #require(Mirror(folder)), second = try #require(Mirror(folder))
        try await first.join()
        try await second.join()

        let result = try await first.client.send(.run(job: "alpha"))
        guard case .run(let record?) = result else {
            Issue.record("No run: \(result)")
            return
        }
        #expect(record.status == .running)
        // What the run changed was sent before the reply, so both already know.
        #expect(first.state?.running == ["alpha": record.id])
        #expect(first.runs["alpha"]?.first?.id == record.id)
        #expect(await eventually { second.state?.running == ["alpha": record.id] })

        #expect(await eventually { first.runs["alpha"]?.first?.status == .succeeded && second.runs["alpha"]?.first?.status == .succeeded })
        #expect(await eventually { first.state?.running.isEmpty == true && second.state?.running.isEmpty == true })
        // The output is not sent: a client reads the run's log, which the owner writes as it arrives.
        let log = owner.engine.runs.logURL("alpha", record.id)
        #expect((try? String(contentsOf: log, encoding: .utf8)) == "started\nended\n")

        // A second run while the first is going is turned down, without an error.
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        try await first.client.send(.reload)
        #expect(first.state?.entries.map(\.id) == ["alpha", "slow"])
        guard case .run(let slow?) = try await first.client.send(.run(job: "slow")) else {
            Issue.record("The slow job did not start")
            return
        }
        #expect(try await second.client.send(.run(job: "slow")) == .run(nil))
        try await second.client.send(.stop(job: "slow"))
        #expect(await eventually { first.runs["slow"]?.first { $0.id == slow.id }?.status == .stopped })
    }

    @Test func whatWasAskedIsDoneAndShownBeforeTheReply() async throws {
        let owner = try Owner(folder)
        defer { owner.stop() }
        let mirror = try #require(Mirror(folder))
        try await mirror.join()
        #expect(mirror.state?.entries.isEmpty == true)

        guard case .job(var job) = try await mirror.client.send(.createJob(group: nil)) else {
            Issue.record("No job")
            return
        }
        #expect(mirror.state?.entries.map(\.id) == [job.id])
        #expect(folder.exists("jobs/\(job.id).yaml"))

        job.name = "Renamed"
        job.schedule = .every(minutes: 15)
        job.run = folder.script("renamed.sh", "#!/bin/sh\necho hi\n")
        #expect(try await mirror.client.send(.updateJob(job)) == .done)
        #expect(mirror.state?.entries.first?.job == job)
        #expect(mirror.state?.nextRuns[job.id] != nil)
        #expect(owner.engine.jobs.entry(job.id)?.job == job)

        guard case .id(let group?) = try await mirror.client.send(.createGroup(name: "Backups")) else {
            Issue.record("No group")
            return
        }
        #expect(mirror.state?.groups.map(\.name) == ["Backups"])
        guard case .id(let moved?) = try await mirror.client.send(.moveJob(job: job.id, toGroup: group)) else {
            Issue.record("Not moved")
            return
        }
        #expect(moved == "\(group)/\(job.id)")
        // The move comes with the jobs as they are after it.
        #expect(mirror.moves == [Move(old: job.id, new: moved)])
        #expect(mirror.state?.entries.map(\.id) == [moved])
        #expect(mirror.state?.groups.first?.jobIDs == [moved])

        #expect(try await mirror.client.send(.renameGroup(group: group, name: "Nightly backups")) == .done)
        #expect(mirror.state?.groups.first?.name == "Nightly backups")
        let renamed = try #require(mirror.state?.groups.first?.id)
        let inGroup = try #require(mirror.state?.entries.first?.id)

        guard case .id(let loose?) = try await mirror.client.send(.removeFromGroup(job: inGroup)) else {
            Issue.record("Not taken out")
            return
        }
        #expect(mirror.state?.entries.map(\.id) == [loose])
        #expect(try await mirror.client.send(.deleteJob(loose)) == .done)
        #expect(mirror.state?.entries.isEmpty == true)
        #expect(try await mirror.client.send(.deleteGroup(renamed)) == .done)
        #expect(mirror.state?.groups.isEmpty == true)
        // Deleted by the owner, the owner's way.
        #expect(folder.exists("trash"))
    }

    @Test func groupsRunAndReorder() async throws {
        let quick = folder.script("quick.sh", "#!/bin/sh\necho ok\n")
        folder.write("jobs/nightly.yaml", "name: Nightly\njobs:\n  - id: one\n    name: One\n    run: \(quick)\n  - id: two\n    name: Two\n    run: \(quick)\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let mirror = try #require(Mirror(folder))
        try await mirror.join()

        #expect(try await mirror.client.send(.reorder(group: "nightly", from: 1, to: 0)) == .done)
        #expect(mirror.state?.groups.first?.jobIDs == ["nightly/two", "nightly/one"])

        #expect(try await mirror.client.send(.runGroup(group: "nightly", mode: .inOrder)) == .started(true))
        #expect(mirror.state?.groupRuns["nightly"]?.mode == .inOrder)
        #expect(await eventually { mirror.state?.groupRuns.isEmpty == true })
        #expect(mirror.runs["nightly/one"]?.first?.status == .succeeded)
        #expect(mirror.runs["nightly/two"]?.first?.trigger == .group)

        #expect(try await mirror.client.send(.runGroup(group: "missing", mode: .together)) == .started(false))
        #expect(try await mirror.client.send(.stopGroup(group: "nightly")) == .done)
    }

    @Test func whatCannotBeDoneComesBackInWords() async throws {
        folder.job("alpha")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let mirror = try #require(Mirror(folder))
        try await mirror.join()

        // A job that has gone is not brought back by saving it.
        await #expect(throws: ControlError("“Gone” is no longer there.")) {
            try await mirror.client.send(.updateJob(Job(id: "missing", name: "Gone", run: "/bin/echo", schedule: .manual)))
        }
        #expect(!folder.exists("jobs/missing.yaml"))
        do {
            try await mirror.client.send(.moveJob(job: "alpha", toGroup: "nowhere"))
            Issue.record("Moving to a group that is not there should fail")
        } catch {
            #expect(!error.localizedDescription.isEmpty)
            #expect(error.localizedDescription != ControlError.disconnected.message)
        }
        // The connection is still good afterwards.
        #expect(try await mirror.client.send(.reload) == .done)
    }

    @Test func aBrokenFileAndItsRepairReachClients() async throws {
        folder.job("alpha")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let mirror = try #require(Mirror(folder))
        try await mirror.join()

        folder.write("jobs/alpha.yaml", "name: [broken\n")
        try await mirror.client.send(.reload)
        let broken = try #require(mirror.state?.entries.first)
        #expect(broken.error != nil)
        #expect(broken.hasValidSettings)
        #expect(broken.job.name == "alpha")

        #expect(try await mirror.client.send(.restoreLastValid(id: "alpha")) == .done)
        #expect(mirror.state?.entries.first?.error == nil)
    }

    @Test func helloComesFirstAndVersionsMustMatch() async throws {
        let owner = try Owner(folder)
        defer { owner.stop() }

        let rude = try #require(Mirror(folder))
        await #expect(throws: ControlError("Say hello first.")) { try await rude.client.send(.reload) }
        #expect(owner.server.participants.isEmpty)

        let old = try #require(Mirror(folder))
        do {
            try await old.join(protocolVersion: ControlProtocol.version + 1)
            Issue.record("A different version should be turned away")
        } catch {
            #expect(error.localizedDescription.contains("different versions"))
        }
        #expect(await eventually { old.closed })
        #expect(owner.server.participants.isEmpty)
    }

    @Test func preferencesAndTokenGoThroughTheHost() async throws {
        let owner = try Owner(folder)
        defer { owner.stop() }
        let first = try #require(Mirror(folder)), second = try #require(Mirror(folder))
        try await first.join()
        try await second.join()

        owner.host.mcpStatus = MCPStatus(state: .listening(port: 4242), helperConnections: 1)
        try await first.client.send(.settingsChanged)
        #expect(owner.host.settingsChanges == 1)
        // The other client is told; the one that made the change is not.
        #expect(await eventually { second.settingsChanges == 1 })
        #expect(first.settingsChanges == 0)
        #expect(first.state?.mcp == MCPStatus(state: .listening(port: 4242), helperConnections: 1))

        try await second.client.send(.newMCPToken)
        #expect(owner.host.tokens == 1)

        owner.server.noteSettingsChanged()
        #expect(await eventually { first.settingsChanges == 1 && second.settingsChanges == 2 })
    }

    @Test func clientsHearThatTheOwnerIsGoing() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        let mirror = try #require(Mirror(folder))
        try await mirror.join()

        owner.server.stop(.quitting)
        owner.engine.shutdown()
        owner.lock.release()
        #expect(await eventually { mirror.closed })
        #expect(mirror.leaving == .quitting)
        await #expect(throws: ControlError.disconnected) { try await mirror.client.send(.reload) }
        // Nothing listens there any more.
        #expect(Mirror(folder) == nil)
        #expect(OwnerLock(support: folder.support).acquire(as: OwnerLock.terminal))
    }

    @Test func aClientThatLeavesIsForgotten() async throws {
        let owner = try Owner(folder)
        defer { owner.stop() }
        var mirror: Mirror? = try #require(Mirror(folder))
        try await mirror?.join()
        #expect(owner.server.participants.count == 1)
        mirror?.client.close()
        mirror = nil
        #expect(await eventually { owner.server.participants.isEmpty })
        // And the owner carries on.
        let next = try #require(Mirror(folder))
        try await next.join()
        #expect(owner.server.participants.count == 1)
    }

    @Test func manyLinesArriveWholeAndInOrder() async throws {
        let owner = try Owner(folder)
        defer { owner.stop() }
        let mirror = try #require(Mirror(folder))
        try await mirror.join()
        // Sent at once, answered in order: the folder holds as many jobs as were asked for.
        var names: [String] = []
        for _ in 0..<40 {
            guard case .job(let job) = try await mirror.client.send(.createJob(group: nil)) else { continue }
            names.append(job.id)
        }
        #expect(Set(names).count == 40)
        #expect(mirror.state?.entries.count == 40)
        #expect(mirror.state == owner.engine.controlState(mcp: owner.host.mcpStatus))
    }
}
