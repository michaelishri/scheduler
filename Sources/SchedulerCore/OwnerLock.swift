import Darwin
import Foundation

/// The lock that says which program is running the jobs.
///
/// Jobs must be timed and run by one program at a time: the app, or a terminal version when the app
/// is not open. Whoever holds this lock is that program, the owner. Every other copy connects to it
/// instead of running anything itself (see `MCPAccess.controlSocketPath`).
///
/// The lock is a file in the support folder, locked with `flock`. macOS lets go of it when its
/// holder goes away for any reason, so a crash never leaves it stuck.
public final class OwnerLock: @unchecked Sendable {
    /// Who holds the lock, as the holder wrote it into the file.
    public struct Holder: Codable, Equatable, Sendable {
        /// "app" or "terminal".
        public var kind: String
        public var pid: Int32

        public init(kind: String, pid: Int32) {
            self.kind = kind
            self.pid = pid
        }
    }

    public static let app = "app"
    public static let terminal = "terminal"

    public let url: URL
    private let state = NSLock()
    private var descriptor: Int32 = -1

    public init(support: URL) {
        url = support.appendingPathComponent("owner.lock")
    }

    deinit { release() }

    public var isHeld: Bool {
        state.lock()
        defer { state.unlock() }
        return descriptor >= 0
    }

    /// Takes the lock if nobody else holds it. True when this now holds it (or already did).
    @discardableResult
    public func acquire(as kind: String) -> Bool {
        state.lock()
        defer { state.unlock() }
        guard descriptor < 0 else { return true }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Closed in any program this one starts: a job must never keep the lock alive after its owner has gone.
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        if let data = try? JSONEncoder().encode(Holder(kind: kind, pid: getpid())) {
            ftruncate(fd, 0)
            _ = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
        }
        descriptor = fd
        return true
    }

    /// Lets go of the lock. The file stays: removing it would let two programs lock two different files.
    public func release() {
        state.lock()
        defer { state.unlock() }
        guard descriptor >= 0 else { return }
        ftruncate(descriptor, 0)
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    /// Closes the file without unlocking it, which is all that happens when the holder dies.
    /// For tests of what is left behind then.
    func abandon() {
        state.lock()
        defer { state.unlock() }
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    /// A second descriptor for the same open file, as a program started without care would inherit.
    func duplicateForTests() -> Int32 {
        state.lock()
        defer { state.unlock() }
        return dup(descriptor)
    }

    /// Who the file says holds the lock. Only a hint: it is what the last holder wrote, and is empty
    /// once a holder has let go properly. Whether the lock is free is found out by trying to take it.
    public func holder() -> Holder? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(Holder.self, from: data)
    }
}
