import Darwin
import Foundation

/// One end of a control connection: lines of JSON in both directions over a socket.
///
/// Lines are read on a thread of the connection's own and written on a queue of its own, so neither
/// end can hold up the main thread: a copy of Scheduler that has stopped reading only loses its
/// connection.
final class LineConnection: @unchecked Sendable {
    /// More unsent bytes than this and the other end is taken to be stuck.
    static let backlogLimit = 32 * 1024 * 1024

    private let descriptor: Int32
    private let writes: DispatchQueue
    private let state = NSLock()
    private var closed = false
    private var backlog = 0
    private let onLine: @Sendable (Data) -> Void
    private let onClose: @Sendable () -> Void

    /// Takes over `descriptor`, and closes it when the connection ends. `onLine` is called for each
    /// line, in order, and `onClose` once, both on the connection's reading thread.
    init(descriptor: Int32, onLine: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable () -> Void) {
        self.descriptor = descriptor
        self.onLine = onLine
        self.onClose = onClose
        writes = DispatchQueue(label: "cc.mishri.scheduler.control.write")
        // Writing to an end that has gone away is an error to handle, not a signal that ends the program.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    func start() {
        let thread = Thread { [self] in read() }
        thread.name = "cc.mishri.scheduler.control.read"
        thread.stackSize = 512 * 1024
        thread.start()
    }

    private func read() {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            pending.append(buffer, count: count)
            while let end = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<end]
                if !line.isEmpty { onLine(Data(line)) }
                pending = Data(pending[pending.index(after: end)...])
            }
        }
        state.lock()
        closed = true
        state.unlock()
        // After whatever is still being written, so the descriptor's number cannot be reused under a write.
        writes.async { [descriptor] in Darwin.close(descriptor) }
        onClose()
    }

    /// Sends one line. Returns at once; the line goes out in the order it was sent.
    func send(_ line: Data) {
        state.lock()
        guard !closed else {
            state.unlock()
            return
        }
        backlog += line.count + 1
        let stuck = backlog > Self.backlogLimit
        state.unlock()
        if stuck {
            close()
            return
        }
        writes.async { [self] in
            var data = line
            data.append(0x0A)
            let sent = data.withUnsafeBytes { bytes -> Bool in
                var offset = 0
                while offset < bytes.count {
                    state.lock()
                    let over = closed
                    state.unlock()
                    if over { return false }
                    let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            state.lock()
            backlog -= line.count + 1
            state.unlock()
            if !sent { close() }
        }
    }

    /// Ends the connection once everything sent so far has gone out.
    func finish() {
        writes.async { [self] in close() }
    }

    /// Ends the connection now. The reading thread notices, closes the socket and calls `onClose`.
    func close() {
        // Under the lock: the socket is only closed after `closed` is set under it, so until then
        // the descriptor is certainly still this connection's.
        state.lock()
        if !closed { shutdown(descriptor, SHUT_RDWR) }
        state.unlock()
    }
}
