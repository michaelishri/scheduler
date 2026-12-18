import Darwin
import Foundation
import SchedulerCore
import Testing
@testable import SchedulerControl

/// The app taking the jobs from a terminal version that has them.
@MainActor
@Suite struct TakeoverTests {
    let folder = Folder()

    /// The answers to give, and a record of what was asked.
    @MainActor
    final class Script {
        var busy: Takeover.Choice = .wait
        /// What to answer while waiting, and how long after the prompt appears. Nil never answers.
        var impatience: (after: Duration, choice: Takeover.Choice)?
        var keepTrying = false
        var asked: [String] = []
        var waitingWasDismissed = false

        var prompts: Takeover.Prompts {
            Takeover.Prompts(
                busy: { count in
                    self.asked.append("busy \(count)")
                    return self.busy
                },
                waiting: { count in
                    self.asked.append("waiting \(count)")
                    if let impatience = self.impatience {
                        try? await Task.sleep(for: impatience.after)
                        if !Task.isCancelled { return impatience.choice }
                    } else {
                        // Until the wait is over.
                        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
                    }
                    self.waitingWasDismissed = true
                    return .wait
                },
                unreachable: {
                    self.asked.append("unreachable")
                    return self.keepTrying
                }
            )
        }
    }

    private func takeover(_ lock: OwnerLock) -> Takeover {
        Takeover(lock: lock, path: folder.access.controlSocketPath, me: Participant(kind: OwnerLock.app, version: "test"))
    }

    @Test func nobodyHasTheJobs() async {
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        #expect(await takeover(lock).run(script.prompts) == .owner)
        #expect(lock.isHeld)
        #expect(script.asked.isEmpty)
    }

    @Test func anIdleTerminalVersionGivesThemUpUnasked() async throws {
        folder.job("alpha")
        let owner = try Owner(folder)
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        #expect(await takeover(lock).run(script.prompts) == .owner)
        #expect(lock.isHeld)
        #expect(!owner.lock.isHeld)
        #expect(owner.host.resignations == 1)
        #expect(script.asked.isEmpty)
    }

    @Test func waitingForAJobToEnd() async throws {
        folder.job("brief", "#!/bin/sh\nsleep 0.6\n")
        let owner = try Owner(folder)
        let run = try #require(owner.engine.runNow("brief"))
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        script.busy = .wait
        #expect(await takeover(lock).run(script.prompts) == .owner)
        #expect(script.asked == ["busy 1", "waiting 1"])
        #expect(owner.engine.runs.run(run.id, job: "brief")?.status == .succeeded)
        #expect(lock.isHeld)
        // The "waiting" prompt was told to go away.
        #expect(await eventually { script.waitingWasDismissed })
    }

    @Test func stoppingTheJobsAtOnce() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        let run = try #require(owner.engine.runNow("slow"))
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        script.busy = .stopNow
        #expect(await takeover(lock).run(script.prompts) == .owner)
        #expect(script.asked == ["busy 1"])
        #expect(owner.engine.runs.run(run.id, job: "slow")?.status == .stopped)
        #expect(lock.isHeld)
    }

    @Test func quittingLeavesTheJobsWhereTheyAre() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        #expect(owner.engine.runNow("slow") != nil)
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        script.busy = .quit
        #expect(await takeover(lock).run(script.prompts) == .declined)
        #expect(!lock.isHeld)
        #expect(owner.lock.isHeld)
        #expect(owner.engine.isRunning("slow"))
        #expect(owner.server.isListening)
    }

    @Test func losingPatienceWhileWaiting() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        let run = try #require(owner.engine.runNow("slow"))
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        script.busy = .wait
        script.impatience = (.milliseconds(200), .stopNow)
        #expect(await takeover(lock).run(script.prompts) == .owner)
        #expect(script.asked == ["busy 1", "waiting 1"])
        #expect(owner.engine.runs.run(run.id, job: "slow")?.status == .stopped)
        #expect(lock.isHeld)
    }

    @Test func givingUpWhileWaiting() async throws {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let owner = try Owner(folder)
        defer { owner.stop() }
        #expect(owner.engine.runNow("slow") != nil)
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        script.busy = .wait
        script.impatience = (.milliseconds(200), .quit)
        #expect(await takeover(lock).run(script.prompts) == .declined)
        #expect(owner.lock.isHeld)
        #expect(owner.engine.isRunning("slow"))
        // The owner is not left waiting to hand over to someone who has gone.
        owner.engine.stop("slow")
        #expect(await eventually { owner.engine.isIdle && owner.server.participants.isEmpty })
        let watcher = try #require(Mirror(folder))
        try await watcher.join()
        #expect(owner.lock.isHeld)
        #expect(owner.host.resignations == 0)
    }

    @Test func anotherCopyOfTheAppKeepsThem() async throws {
        let owner = try Owner(folder, kind: OwnerLock.app)
        defer { owner.stop() }
        owner.host.allowsHandover = false
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        #expect(await takeover(lock).run(script.prompts) == .otherApp(pid: getpid()))
        #expect(owner.lock.isHeld)
        #expect(script.asked.isEmpty)
    }

    @Test func aHolderThatDoesNotAnswer() async {
        // The lock is held, but nothing listens: a copy that is stuck.
        let stuck = OwnerLock(support: folder.support)
        #expect(stuck.acquire(as: OwnerLock.terminal))
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        let takeover = takeover(lock)
        takeover.patience = .milliseconds(300)
        #expect(await takeover.run(script.prompts) == .declined)
        #expect(script.asked == ["unreachable"])
        #expect(!lock.isHeld)

        // Told to keep trying, it gets the jobs once the stuck copy is gone.
        script.keepTrying = true
        script.asked = []
        async let outcome = takeover.run(script.prompts)
        #expect(await eventually { script.asked == ["unreachable"] })
        stuck.release()
        #expect(await outcome == .owner)
    }

    @Test func anOwnerThatIsStillStartingIsWaitedFor() async throws {
        // The lock first, the socket a moment later, as a copy that is starting up has them.
        let starting = OwnerLock(support: folder.support)
        #expect(starting.acquire(as: OwnerLock.terminal))
        let lock = OwnerLock(support: folder.support)
        let script = Script()
        async let outcome = takeover(lock).run(script.prompts)
        try await Task.sleep(for: .milliseconds(300))
        let engine = folder.makeEngine()
        let host = TestHost(engine: engine, lock: starting)
        let server = ControlServer(
            engine: engine, path: folder.access.controlSocketPath,
            owner: Participant(kind: OwnerLock.terminal, version: "test"), host: host
        )
        try server.start()
        #expect(await outcome == .owner)
        #expect(script.asked.isEmpty)
        #expect(host.resignations == 1)
    }
}
