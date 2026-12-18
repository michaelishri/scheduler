import Darwin
import Foundation
import SchedulerCore
import Testing
@testable import SchedulerControl

/// One copy taking the jobs over from another.
@MainActor
@Suite struct HandoverTests {
    let folder = Folder()

    private func ask(_ mirror: Mirror, _ mode: HandoverMode) async throws -> HandoverAnswer {
        guard case .handover(let answer) = try await mirror.client.send(.handover(mode)) else {
            throw ControlError("Not an answer to a hand-over")
        }
        return answer
    }

    @Test func anIdleOwnerHandsOverAtOnce() async throws {
        folder.job("alpha")
        let owner = try Owner(folder)
        let asker = try #require(Mirror(folder)), bystander = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        try await bystander.join()

        #expect(try await ask(asker, .ifIdle) == .granted)
        // By the time the answer is there, the old owner has let go of everything.
        #expect(owner.host.wasListeningAtResign == false)
        #expect(!owner.lock.isHeld)
        #expect(!owner.server.isListening)
        #expect(owner.host.resignations == 1)
        let lock = OwnerLock(support: folder.support)
        #expect(lock.acquire(as: OwnerLock.app))
        // Everyone was told why the connection is ending.
        #expect(await eventually { asker.closed && bystander.closed })
        #expect(bystander.leaving == .handingOver)

        // The next owner starts on the same socket, and the bystander finds it there.
        lock.release()
        let next = try Owner(folder, kind: OwnerLock.app)
        defer { next.stop() }
        let again = try #require(Mirror(folder))
        #expect(try await again.join().owner.kind == OwnerLock.app)
        #expect(again.state?.entries.map(\.id) == ["alpha"])
    }

    @Test func aBusyOwnerSaysHowManyAndKeepsGoing() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        try await asker.client.send(.run(job: "slow"))

        #expect(try await ask(asker, .ifIdle) == .busy(running: 1))
        #expect(owner.lock.isHeld)
        #expect(owner.server.isListening)
        #expect(owner.engine.isRunning("slow"))
        #expect(!asker.closed)
    }

    @Test func waitingEndsWhenTheJobsDo() async throws {
        folder.job("brief", "#!/bin/sh\nsleep 0.4\n")
        let owner = try Owner(folder)
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        guard case .run(let run?) = try await asker.client.send(.run(job: "brief")) else {
            Issue.record("Not started")
            return
        }

        #expect(try await ask(asker, .whenIdle) == .granted)
        // The job was left to finish.
        #expect(owner.engine.runs.run(run.id, job: "brief")?.status == .succeeded)
        #expect(!owner.lock.isHeld)
        #expect(OwnerLock(support: folder.support).acquire(as: OwnerLock.app))
    }

    @Test func waitingCoversAGroupRunInOrder() async throws {
        let brief = folder.script("brief.sh", "#!/bin/sh\nsleep 0.2\n")
        folder.write("jobs/nightly.yaml", "name: Nightly\njobs:\n  - id: one\n    name: One\n    run: \(brief)\n  - id: two\n    name: Two\n    run: \(brief)\n")
        let owner = try Owner(folder)
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        #expect(try await asker.client.send(.runGroup(group: "nightly", mode: .inOrder)) == .started(true))

        #expect(try await ask(asker, .whenIdle) == .granted)
        // Both jobs had their turn before the owner let go.
        #expect(owner.engine.runs.latest("nightly/one")?.status == .succeeded)
        #expect(owner.engine.runs.latest("nightly/two")?.status == .succeeded)
    }

    @Test func nowStopsWhatIsRunning() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        guard case .run(let run?) = try await asker.client.send(.run(job: "slow")) else {
            Issue.record("Not started")
            return
        }

        #expect(try await ask(asker, .now) == .granted)
        #expect(owner.engine.runs.run(run.id, job: "slow")?.status == .stopped)
        #expect(!owner.lock.isHeld)
        // The next owner reads that run as stopped, not as one that was cut short by a crash.
        let lock = OwnerLock(support: folder.support)
        #expect(lock.acquire(as: OwnerLock.app))
        let engine = folder.makeEngine()
        #expect(engine.runs.run(run.id, job: "slow")?.status == .stopped)
        engine.shutdown()
    }

    @Test func impatienceAfterWaitingAnswersBothRequests() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        try await asker.client.send(.run(job: "slow"))

        async let patient = ask(asker, .whenIdle)
        // Let the first request arrive before the second.
        #expect(try await asker.client.send(.reload) == .done)
        #expect(try await ask(asker, .now) == .granted)
        #expect(try await patient == .granted)
        #expect(!owner.lock.isHeld)
    }

    @Test func aWaitCanBeCalledOff() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        try await asker.client.send(.run(job: "slow"))

        async let patient = ask(asker, .whenIdle)
        #expect(try await asker.client.send(.reload) == .done)
        #expect(try await asker.client.send(.cancelHandover) == .done)
        #expect(try await patient == .refused("Cancelled."))
        #expect(owner.lock.isHeld)
        #expect(owner.engine.isRunning("slow"))

        // Nothing is still waiting: when the job ends, the owner stays the owner.
        try await asker.client.send(.stop(job: "slow"))
        #expect(await eventually { owner.engine.isIdle })
        try await asker.client.send(.reload)
        #expect(owner.lock.isHeld)
        #expect(owner.server.isListening)
    }

    @Test func aWaiterThatLeavesIsForgotten() async throws {
        folder.job("brief", "#!/bin/sh\nsleep 0.5\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        let asker = try #require(Mirror(folder))
        try await asker.join(kind: OwnerLock.app)
        try await asker.client.send(.run(job: "brief"))
        asker.client.post(.handover(.whenIdle))
        #expect(try await asker.client.send(.reload) == .done)
        asker.client.close()

        #expect(await eventually { owner.engine.isIdle && owner.server.participants.isEmpty })
        // It went away before the jobs were quiet, so nobody was handed anything.
        let watcher = try #require(Mirror(folder))
        try await watcher.join()
        #expect(owner.lock.isHeld)
        #expect(owner.host.resignations == 0)
    }

    @Test func theAppKeepsTheJobs() async throws {
        let owner = try Owner(folder, kind: OwnerLock.app)
        defer { owner.stop() }
        owner.host.allowsHandover = false
        let asker = try #require(Mirror(folder))
        try await asker.join()
        for mode in [HandoverMode.ifIdle, .whenIdle, .now] {
            guard case .refused = try await ask(asker, mode) else {
                Issue.record("\(mode) should be refused")
                continue
            }
        }
        #expect(owner.lock.isHeld)
        #expect(owner.server.isListening)
    }
}
