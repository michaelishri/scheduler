import Darwin
import Foundation

/// Where the pieces that let agents connect over MCP are kept: the token that local HTTP clients
/// must send, and the socket the `scheduler-mcp` command reaches the running app through.
public struct MCPAccess: Sendable {
    /// The app's support folder (see `Engine.Locations`).
    public let support: URL

    public init(support: URL) {
        self.support = support
    }

    /// For the app's usual folders, or the throwaway ones under `$SCHEDULER_HOME`.
    public static var standard: MCPAccess { MCPAccess(support: Engine.Locations.standard.support) }

    /// The name the app's preferences are stored under. A throwaway `SCHEDULER_HOME` has its own,
    /// so trying things out never changes the real preferences.
    /// `$SCHEDULER_DEFAULTS` names another still, for tests that must not share even that.
    public static var preferencesDomain: String {
        let environment = ProcessInfo.processInfo.environment
        if let named = environment["SCHEDULER_DEFAULTS"], !named.isEmpty { return named }
        let sandboxed = !(environment["SCHEDULER_HOME"] ?? "").isEmpty
        return sandboxed ? sandboxPreferencesDomain : appPreferencesDomain
    }

    public static let appPreferencesDomain = "cc.mishri.scheduler"
    public static let sandboxPreferencesDomain = "cc.mishri.scheduler.sandbox"
    /// The preference that switches MCP on, as `AppSettings.mcpEnabled` stores it.
    public static let enabledKey = "mcpEnabled"

    // MARK: Token

    public var tokenURL: URL { support.appendingPathComponent("mcp-token") }

    /// The token local HTTP clients must send, made the first time it is asked for.
    public func token() throws -> String {
        if let text = try? String(contentsOf: tokenURL, encoding: .utf8) {
            let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.count >= 32 { return token }
        }
        return try newToken()
    }

    /// Replaces the token. Clients holding the old one are refused from then on.
    @discardableResult
    public func newToken() throws -> String {
        // The system's generator is a cryptographic one.
        var generator = SystemRandomNumberGenerator()
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let files = FileManager.default
        // Made readable by this user only before anything is written to it.
        if !files.fileExists(atPath: tokenURL.path) {
            guard files.createFile(atPath: tokenURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The token file could not be created."])
            }
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        let handle = try FileHandle(forWritingTo: tokenURL)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((token + "\n").utf8))
        return token
    }

    // MARK: Socket

    /// A socket address for `path`. Nil when the path is too long for one.
    public static func socketAddress(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count <= longestSocketPath else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    /// Connects to the socket at `path`. Returns its descriptor, or nil when nothing is listening there.
    public static func connect(to path: String) -> Int32? {
        guard var address = socketAddress(path) else { return nil }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let joined = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard joined == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// The longest path a Unix socket can have here, without its closing zero byte.
    static let longestSocketPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// The socket the `scheduler-mcp` command reaches the app through.
    public var socketPath: String { socketPath(named: "mcp") }

    /// The socket other copies of Scheduler reach the one running the jobs through (see `OwnerLock`).
    /// Unlike the MCP socket it is there whenever Scheduler is running: it lets this user's own
    /// copies of Scheduler work together, and they can already change every job file.
    public var controlSocketPath: String { socketPath(named: "control") }

    /// A socket's path: in the support folder, or, when that path is too long for a socket,
    /// in a folder of this user's own under /tmp, named after the support folder.
    private func socketPath(named name: String) -> String {
        let preferred = support.appendingPathComponent(name + ".sock").path
        if preferred.utf8.count <= Self.longestSocketPath { return preferred }
        // FNV-1a: the same name every time, for every program that looks for it.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in support.path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let file = String(hash, radix: 16) + (name == "mcp" ? "" : "-" + name)
        return "/tmp/scheduler-mcp-\(getuid())/\(file).sock"
    }
}
