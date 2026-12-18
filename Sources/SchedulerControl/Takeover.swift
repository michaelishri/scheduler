import Foundation
import SchedulerCore

/// How a copy of Scheduler that means to run the jobs itself gets them from whoever has them.
///
/// The app does this when it opens while a terminal version is running the jobs: the app wins.
/// When nothing is running the jobs change hands at once. When something is, the person chooses:
/// wait for it, stop it, or leave things as they are.
@MainActor
public final class Takeover {
    public enum Outcome: Equatable, Sendable {
        /// This copy holds the lock now and should start running the jobs.
        case owner
        /// Another copy of the app has the jobs. This one should give way to it.
        case otherApp(pid: Int32)
        /// The person chose to leave the jobs where they are.
        case declined
        /// It could not be done, with why.
        case failed(String)
    }

    public enum Choice: Sendable {
        case wait, stopNow, quit
    }

    /// The questions this may need answered. Each is asked on the main actor.
    public struct Prompts: Sendable {
        /// The other copy is running this many jobs: wait for them, stop them, or quit?
        public var busy: @MainActor @Sendable (Int) async -> Choice
        /// Shown while waiting for those jobs to end. Answer `.stopNow` or `.quit` to stop waiting.
        /// The task is cancelled when the wait is over first, and the prompt should then go away
        /// (what it returns no longer matters).
        public var waiting: @MainActor @Sendable (Int) async -> Choice
        /// The other copy holds the lock but does not answer. True to keep trying.
        public var unreachable: @MainActor @Sendable () async -> Bool

        public init(
            busy: @escaping @MainActor @Sendable (Int) async -> Choice,
            waiting: @escaping @MainActor @Sendable (Int) async -> Choice,
            unreachable: @escaping @MainActor @Sendable () async -> Bool
        ) {
            self.busy = busy
            self.waiting = waiting
            self.unreachable = unreachable
        }
    }

    private let lock: OwnerLock
    private let path: String
    private let me: Participant
    /// How long a holder of the lock may stay silent before the person is asked what to do.
    public var patience: Duration = .seconds(4)

    public init(lock: OwnerLock, path: String, me: Participant) {
        self.lock = lock
        self.path = path
        self.me = me
    }

    private enum Settled: Sendable {
        case granted
        case quit
        case refused(String)
        /// The other copy went away in the middle: look again.
        case lost
    }

    public func run(_ prompts: Prompts) async -> Outcome {
        let step = Duration.milliseconds(100)
        var silent = Duration.zero
        while true {
            if lock.acquire(as: me.kind) { return .owner }
            guard let client = ControlClient(path: path) else {
                // Whoever has the lock is still starting up, or has just gone.
                if silent >= patience {
                    guard await prompts.unreachable() else { return .declined }
                    silent = .zero
                }
                try? await Task.sleep(for: step)
                silent += step
                continue
            }
            let welcome: Welcome
            do {
                guard case .welcome(let reply) = try await client.send(.hello(me)) else {
                    client.close()
                    return .failed("The copy of Scheduler that runs the jobs gave an answer this one does not understand.")
                }
                welcome = reply
            } catch let error as ControlError where error == .disconnected {
                try? await Task.sleep(for: step)
                continue
            } catch {
                client.close()
                return .failed(error.localizedDescription)
            }
            silent = .zero
            if welcome.owner.kind == OwnerLock.app, me.kind == OwnerLock.app {
                client.close()
                return .otherApp(pid: welcome.owner.pid)
            }
            let settled = await settle(with: client, prompts)
            client.close()
            switch settled {
            case .granted:
                // The lock was let go before the answer was sent. If another copy slips in first, ask that one.
                for _ in 0..<50 {
                    if lock.acquire(as: me.kind) { return .owner }
                    try? await Task.sleep(for: step)
                }
            case .quit:
                return .declined
            case .refused(let why):
                return .failed(why)
            case .lost:
                try? await Task.sleep(for: step)
            }
        }
    }

    private nonisolated func ask(_ client: ControlClient, _ mode: HandoverMode) async -> Settled {
        do {
            guard case .handover(let answer) = try await client.send(.handover(mode)) else { return .lost }
            switch answer {
            case .granted: return .granted
            case .refused(let why): return .refused(why)
            // Only an answer to "if idle"; handled by the caller.
            case .busy: return .lost
            }
        } catch {
            return .lost
        }
    }

    private func settle(with client: ControlClient, _ prompts: Prompts) async -> Settled {
        let running: Int
        do {
            guard case .handover(let answer) = try await client.send(.handover(.ifIdle)) else { return .lost }
            switch answer {
            case .granted: return .granted
            case .refused(let why): return .refused(why)
            case .busy(let count): running = count
            }
        } catch {
            return .lost
        }
        switch await prompts.busy(running) {
        case .quit:
            return .quit
        case .stopNow:
            return await ask(client, .now)
        case .wait:
            break
        }

        // Two things can end the wait: the jobs ending, and the person's patience.
        enum Ended: Sendable {
            case answered(Settled)
            case chose(Choice)
        }
        return await withTaskGroup(of: Ended.self) { group in
            group.addTask { .answered(await self.ask(client, .whenIdle)) }
            group.addTask { .chose(await prompts.waiting(running)) }
            defer { group.cancelAll() }
            while let ended = await group.next() {
                switch ended {
                case .answered(let settled):
                    return settled
                case .chose(.stopNow):
                    // The owner answers the patient request as well, so the group ends cleanly.
                    return await self.ask(client, .now)
                case .chose(.quit):
                    client.post(.cancelHandover)
                    return .quit
                case .chose(.wait):
                    continue
                }
            }
            return .lost
        }
    }
}
