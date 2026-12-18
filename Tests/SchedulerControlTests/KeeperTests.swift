import Darwin
import Foundation
@testable import SchedulerCore
import Testing
@testable import SchedulerControl

/// A terminal copy keeping itself in a session while other copies come and go.
@MainActor
@Suite struct KeeperTests {
    let folder = Folder()

    private func keeper(protocolVersion: Int = ControlProtocol.version) -> SessionKeeper {
        let folder = folder
        let keeper = SessionKeeper(
            lock: OwnerLock(support: folder.support), path: folder.access.controlSocketPath,
            me: Participant(kind: OwnerLock.terminal, version: "test", protocolVersion: protocolVersion),
            makeLocal: { folder.makeLocal(lock: $0) }
        )
        keeper.retryEvery = .milliseconds(20)
        return keeper
    }

    private var holder: OwnerLock.Holder? { OwnerLock(support: folder.support).holder() }

    @Test func aloneItRunsTheJobs() async throws {
        folder.job("alpha")
        let keeper = keeper()
        var sessions = 0
        keeper.onSession = { session in
            sessions += 1
            // Before anything has happened in it: the jobs are not loaded yet.
            #expect(session.entries.isEmpty)
        }
        #expect(keeper.phase == .starting && keeper.session == nil)
        keeper.start()
        #expect(await eventually { keeper.phase == .owner })
        #expect(keeper.local != nil && keeper.generation == 1 && sessions == 1)
        #expect(keeper.session?.entries.map(\.id) == ["alpha"])
        #expect(holder?.kind == OwnerLock.terminal)

        keeper.stop()
        #expect(keeper.phase == .stopped)
        #expect(holder == nil)
        #expect(keeper.local?.isOver == true)
        // Stopped is stopped.
        keeper.start()
        try await Task.sleep(for: .milliseconds(200))
        #expect(keeper.phase == .stopped && holder == nil)
    }

    @Test func aSecondCopyJoinsTheFirst() async throws {
        folder.job("alpha")
        let first = keeper(), second = keeper()
        first.start()
        #expect(await eventually { first.phase == .owner })
        second.start()
        #expect(await eventually { second.remote != nil })
        #expect(second.phase == .client(of: Participant(kind: OwnerLock.terminal, version: "test")))
        #expect(second.session?.entries.map(\.id) == ["alpha"])

        try await second.session?.run("alpha")
        #expect(await eventually { first.session?.latest("alpha")?.status == .succeeded })
        #expect(await eventually { second.session?.latest("alpha")?.status == .succeeded })

        // A client that quits leaves the owner as it was.
        second.stop()
        #expect(second.phase == .stopped)
        #expect(await eventually { first.local?.participants.isEmpty == true })
        try await Task.sleep(for: .milliseconds(200))
        #expect(second.phase == .stopped)
        #expect(first.phase == .owner && first.generation == 1)
        first.stop()
    }

    @Test func whenTheOwnerQuitsAClientCarriesOn() async throws {
        folder.job("alpha")
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = keeper(), second = keeper(), third = keeper()
        owner.start()
        #expect(await eventually { owner.phase == .owner })
        second.start()
        third.start()
        #expect(await eventually { second.remote != nil && third.remote != nil })
        let run = try #require(try await second.session?.run("slow"))

        owner.stop()
        // One of the two takes the jobs; the other joins it.
        #expect(await eventually {
            [second, third].filter { $0.phase == .owner }.count == 1 && [second, third].filter { $0.remote != nil && $0.generation == 2 }.count == 1
        })
        let heir = second.phase == .owner ? second : third, other = second.phase == .owner ? third : second
        #expect(heir.generation == 2 && heir.local != nil)
        #expect(other.phase == .client(of: Participant(kind: OwnerLock.terminal, version: "test")))
        #expect(heir.session?.entries.map(\.id) == ["alpha", "slow"])
        // The job the old owner was running was stopped by it, and is on record as that.
        #expect(heir.session?.run(run.id, job: "slow")?.status == .stopped)
        #expect(await eventually { other.session?.run(run.id, job: "slow")?.status == .stopped })
        // And the schedule is in working order.
        try await other.session?.run("alpha")
        #expect(await eventually { heir.session?.latest("alpha")?.status == .succeeded })
        heir.stop()
        #expect(await eventually { other.phase == .owner && other.generation == 3 })
        other.stop()
    }

    @Test func whenTheOwnerDiesAClientCarriesOn() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        let run = try #require(owner.engine.runNow("slow"))
        let client = keeper()
        client.start()
        #expect(await eventually { client.remote != nil })

        // No goodbye, nothing tidied: the connection drops and the lock is simply free.
        owner.server.stop()
        owner.lock.abandon()
        #expect(await eventually { client.phase == .owner })
        // The run it left half-way is not shown as still going.
        #expect(client.session?.run(run.id, job: "slow")?.status == .failed)
        #expect(client.session?.isRunning("slow") == false)
        owner.engine.shutdown()
        client.stop()
    }

    @Test func theAppTakesTheJobsAndTheTerminalJoinsIt() async throws {
        folder.job("alpha")
        let terminal = keeper()
        var sessions: [Bool] = []
        terminal.onSession = { sessions.append($0.isOwner) }
        terminal.start()
        #expect(await eventually { terminal.phase == .owner })

        let appLock = OwnerLock(support: folder.support)
        let app = Participant(kind: OwnerLock.app, version: "test")
        let takeover = Takeover(lock: appLock, path: folder.access.controlSocketPath, me: app)
        let nobody = Takeover.Prompts(busy: { _ in .quit }, waiting: { _ in .quit }, unreachable: { false })
        #expect(await takeover.run(nobody) == .owner)
        #expect(terminal.local?.isOver == true)
        // The app is still starting up. The terminal waits for it and does not take the jobs back.
        try await Task.sleep(for: .milliseconds(300))
        #expect(terminal.phase == .starting)
        #expect(terminal.session?.entries.map(\.id) == ["alpha"])

        let owner = try Owner(folder, kind: OwnerLock.app, holding: appLock)
        defer { owner.stop() }
        owner.host.allowsHandover = false
        #expect(await eventually { terminal.phase == .client(of: app) })
        #expect(terminal.generation == 2 && sessions == [true, false])
        #expect(terminal.session?.entries.map(\.id) == ["alpha"])
        try await terminal.session?.run("alpha")
        #expect(await eventually { owner.engine.runs.latest("alpha")?.status == .succeeded })
    }

    @Test func takenOverWhileAJobRuns() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let terminal = keeper()
        terminal.start()
        #expect(await eventually { terminal.phase == .owner })
        let run = try #require(try await terminal.session?.run("slow"))

        let appLock = OwnerLock(support: folder.support)
        let takeover = Takeover(lock: appLock, path: folder.access.controlSocketPath, me: Participant(kind: OwnerLock.app, version: "test"))
        #expect(await takeover.run(Takeover.Prompts(busy: { _ in .stopNow }, waiting: { _ in .quit }, unreachable: { false })) == .owner)
        let owner = try Owner(folder, kind: OwnerLock.app, holding: appLock)
        defer { owner.stop() }
        #expect(await eventually { terminal.remote != nil })
        #expect(terminal.session?.run(run.id, job: "slow")?.status == .stopped)
        #expect(terminal.session?.isRunning("slow") == false)
    }

    @Test func ifWhoeverAskedNeverComesTheJobsAreTakenBack() async throws {
        folder.job("alpha")
        let terminal = keeper()
        terminal.handoverGrace = .milliseconds(600)
        terminal.start()
        #expect(await eventually { terminal.phase == .owner })

        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        #expect(try await asker.client.send(.handover(.now)) == .handover(.granted))
        // For a while the lock is left for whoever asked.
        try await Task.sleep(for: .milliseconds(250))
        #expect(terminal.phase == .starting && holder == nil)
        // It never takes it, so the schedule is not left with nobody running it.
        #expect(await eventually { terminal.phase == .owner })
        #expect(terminal.generation == 2)
        #expect(terminal.session?.entries.map(\.id) == ["alpha"])
        terminal.stop()
    }

    @Test func whenTheAppQuitsTheTerminalCarriesOn() async throws {
        folder.job("alpha")
        let app = try Owner(folder, kind: OwnerLock.app)
        app.host.allowsHandover = false
        let terminal = keeper()
        terminal.start()
        #expect(await eventually { terminal.phase == .client(of: Participant(kind: OwnerLock.app, version: "test")) })

        app.server.stop(.quitting)
        app.engine.shutdown()
        app.lock.release()
        #expect(await eventually { terminal.phase == .owner })
        #expect(terminal.session?.entries.map(\.id) == ["alpha"])
        try await terminal.session?.run("alpha")
        #expect(await eventually { terminal.session?.latest("alpha")?.status == .succeeded })
        terminal.stop()
    }

    @Test func aCopyOfAnotherVersionIsToldSoAndKeepsTrying() async throws {
        let owner = keeper(), other = keeper(protocolVersion: ControlProtocol.version + 1)
        owner.start()
        #expect(await eventually { owner.phase == .owner })
        other.start()
        #expect(await eventually {
            if case .refused(let why) = other.phase { return why.contains("different versions") }
            return false
        })
        #expect(other.session == nil)
        // When the other one quits, this one has the jobs to itself.
        owner.stop()
        #expect(await eventually(timeout: 5) { other.phase == .owner })
        other.stop()
    }

    @Test func aCopyThatHasTheJobsButDoesNotAnswer() async throws {
        let stuck = OwnerLock(support: folder.support)
        #expect(stuck.acquire(as: OwnerLock.terminal))
        let terminal = keeper()
        terminal.patience = .milliseconds(200)
        terminal.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(terminal.phase == .starting)
        #expect(await eventually { terminal.phase == .unreachable })
        #expect(terminal.session == nil)
        stuck.release()
        #expect(await eventually { terminal.phase == .owner })
        terminal.stop()
    }

    @Test func stoppingWhileStillLooking() async throws {
        let stuck = OwnerLock(support: folder.support)
        #expect(stuck.acquire(as: OwnerLock.terminal))
        let terminal = keeper()
        terminal.start()
        try await Task.sleep(for: .milliseconds(100))
        terminal.stop()
        stuck.release()
        try await Task.sleep(for: .milliseconds(200))
        // It does not take the jobs after it was told to stop.
        #expect(terminal.phase == .stopped && terminal.session == nil && holder == nil)
    }
}
