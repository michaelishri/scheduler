import Darwin
import Foundation

/// Listens on a Unix socket that only this user can reach.
///
/// Two things use one: the `scheduler-mcp` command connects to the running app through it, so an MCP
/// client that launches that command talks to the app; and other copies of Scheduler reach the one
/// that is running the jobs through it (see `OwnerLock`).
public final class SocketListener: @unchecked Sendable {
    public struct StartError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let path: String
    /// Called with each new connection's descriptor. Whoever takes it closes it.
    private let accept: @Sendable (Int32) -> Void
    private let queue = DispatchQueue(label: "cc.mishri.scheduler.socket")
    private var source: DispatchSourceRead?

    public init(path: String, accept: @escaping @Sendable (Int32) -> Void) {
        self.path = path
        self.accept = accept
    }

    public func start() throws {
        guard var address = MCPAccess.socketAddress(path) else { throw StartError(message: "The socket’s path is too long: \(path)") }
        let folder = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw StartError(message: "The folder for the socket could not be made. \(error.localizedDescription)")
        }
        // The folder must be this user's own: one made by someone else under /tmp is not to be trusted.
        var info = stat()
        guard stat(folder, &info) == 0, info.st_uid == getuid() else {
            throw StartError(message: "\(folder) belongs to someone else.")
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError(message: "No socket could be made. \(String(cString: strerror(errno)))") }
        // One left behind by an earlier run.
        unlink(path)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            unlink(path)
            throw StartError(message: "The socket could not be opened. \(reason)")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let accept = accept
        source.setEventHandler {
            while true {
                let client = Darwin.accept(fd, nil, nil)
                guard client >= 0 else { return }
                // Only this user's own programs, whatever the file's permissions say.
                var user: uid_t = 0, group: gid_t = 0
                guard getpeereid(client, &user, &group) == 0, user == getuid() else {
                    close(client)
                    continue
                }
                // Accepted sockets start out like the listening one; reads and writes on them should wait.
                _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
                accept(client)
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    public func stop() {
        guard let source else { return }
        // The file goes now, not when the cancelling is done: a listener started straight after this
        // one puts its own file at the same path.
        unlink(path)
        source.cancel()
        self.source = nil
    }
}
