import Darwin
import Foundation
@testable import SchedulerCore
import Testing
@testable import SchedulerControl

@MainActor
@Suite struct OwnerLockTests {
    let folder = Folder()

    @Test func onlyOneHoldsIt() {
        let first = OwnerLock(support: folder.support)
        let second = OwnerLock(support: folder.support)
        #expect(first.acquire(as: OwnerLock.app))
        #expect(first.isHeld)
        #expect(!second.acquire(as: OwnerLock.terminal))
        #expect(!second.isHeld)
        // Asking again changes nothing.
        #expect(first.acquire(as: OwnerLock.app))
        #expect(second.holder() == OwnerLock.Holder(kind: OwnerLock.app, pid: getpid()))

        first.release()
        #expect(!first.isHeld)
        #expect(second.holder() == nil)
        #expect(second.acquire(as: OwnerLock.terminal))
        #expect(first.holder()?.kind == OwnerLock.terminal)
        #expect(!first.acquire(as: OwnerLock.app))
    }

    @Test func aHolderThatGoesAwayLetsGo() {
        var first: OwnerLock? = OwnerLock(support: folder.support)
        #expect(first?.acquire(as: OwnerLock.app) == true)
        first = nil
        #expect(OwnerLock(support: folder.support).acquire(as: OwnerLock.terminal))
    }

    @Test func theFileIsThisUsersOnly() {
        let lock = OwnerLock(support: folder.support)
        #expect(lock.acquire(as: OwnerLock.app))
        var info = stat()
        #expect(stat(lock.url.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }

    /// A job the owner started must not keep the lock alive when the owner dies: the lock is
    /// only freed then if nothing else has the file open, and a job would have, had it been given it.
    @Test func aRunningJobDoesNotKeepIt() async {
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let lock = OwnerLock(support: folder.support)
        #expect(lock.acquire(as: OwnerLock.terminal))
        let engine = folder.makeEngine()
        #expect(engine.runNow("slow")?.status == .running)
        lock.abandon()
        #expect(OwnerLock(support: folder.support).acquire(as: OwnerLock.app))
        engine.shutdown()
    }

    /// The same, shown the other way round: a second handle on the same open file does keep it.
    @Test func abandoningIsARealTest() {
        let lock = OwnerLock(support: folder.support)
        #expect(lock.acquire(as: OwnerLock.terminal))
        let copy = lock.duplicateForTests()
        lock.abandon()
        #expect(!OwnerLock(support: folder.support).acquire(as: OwnerLock.app))
        close(copy)
        #expect(OwnerLock(support: folder.support).acquire(as: OwnerLock.app))
    }
}
