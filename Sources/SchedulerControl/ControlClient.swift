import Darwin
import Foundation
import SchedulerCore

/// A client's end of the control socket: asks the owner for things and hears what it has to say.
public final class ControlClient: @unchecked Sendable {
    private var connection: LineConnection!
    private let state = NSLock()
    private var nextRequest = 1
    private var pending: [Int: CheckedContinuation<ControlResult, any Error>] = [:]
    private var closed = false
    private let onEvent: @MainActor @Sendable (ControlEvent) -> Void
    private let onClose: @MainActor @Sendable () -> Void

    /// Connects to the owner listening at `path`. Nil when nothing is listening there.
    ///
    /// `onEvent` and `onClose` are called on the main actor, in the order things arrived. A reply
    /// is delivered in that same order, so what the owner sent before it has been handled by then.
    public init?(
        path: String,
        onEvent: @escaping @MainActor @Sendable (ControlEvent) -> Void = { _ in },
        onClose: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        guard let descriptor = MCPAccess.connect(to: path) else { return nil }
        self.onEvent = onEvent
        self.onClose = onClose
        connection = LineConnection(
            descriptor: descriptor,
            onLine: { [weak self] line in self?.received(line) },
            onClose: { [weak self] in self?.ended() }
        )
        connection.start()
    }

    deinit { connection?.close() }

    private func received(_ line: Data) {
        guard let envelope = ControlEnvelope.decode(line) else { return }
        // One queue for events and replies alike keeps them in the order the owner sent them.
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                if let event = envelope.event {
                    onEvent(event)
                } else if let id = envelope.id {
                    state.lock()
                    let waiter = pending.removeValue(forKey: id)
                    state.unlock()
                    if let result = envelope.result {
                        waiter?.resume(returning: result)
                    } else {
                        waiter?.resume(throwing: ControlError(envelope.error ?? "The request could not be carried out."))
                    }
                }
            }
        }
    }

    private func ended() {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                state.lock()
                closed = true
                let waiters = pending
                pending = [:]
                state.unlock()
                for waiter in waiters.values { waiter.resume(throwing: ControlError.disconnected) }
                onClose()
            }
        }
    }

    /// Asks the owner for something and waits for its reply. Throws what the owner said when it
    /// could not be done, and `ControlError.disconnected` when the owner went away first.
    @discardableResult
    public func send(_ request: ControlRequest) async throws -> ControlResult {
        try await withCheckedThrowingContinuation { continuation in
            state.lock()
            guard !closed else {
                state.unlock()
                continuation.resume(throwing: ControlError.disconnected)
                return
            }
            let id = nextRequest
            nextRequest += 1
            pending[id] = continuation
            state.unlock()
            connection.send(ControlEnvelope.encode(ControlEnvelope(id: id, request: request)))
        }
    }

    /// Sends a request without waiting for the reply, for when this copy is on its way out.
    public func post(_ request: ControlRequest) {
        state.lock()
        let id = nextRequest
        nextRequest += 1
        state.unlock()
        connection.send(ControlEnvelope.encode(ControlEnvelope(id: id, request: request)))
    }

    /// Ends the connection. `onClose` is still called.
    public func close() {
        connection.close()
    }
}
