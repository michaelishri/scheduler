import Darwin
import Foundation

public struct LaunchError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let what: String

    public var description: String { "\(what): \(String(cString: strerror(code)))" }
}

/// How a child process ended.
public enum ExitStatus: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)

    init(waitStatus status: Int32) {
        let signal = status & 0x7f
        self = signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
    }
}

/// Starts a program in its own process group, with stdout and stderr sharing one pipe.
///
/// The process group is what lets Stop end a script together with everything it started,
/// and the shared pipe keeps the two streams in the order they were written.
public enum ProcessLauncher {
    public struct Child: Sendable {
        public let pid: pid_t
        /// Read end of the output pipe. The caller closes it.
        public let outputFD: Int32
    }

    public static func launch(
        executable: String, arguments: [String], environment: [String: String], directory: String?
    ) throws -> Child {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw LaunchError(code: errno, what: "Could not create a pipe") }
        let readEnd = ends[0], writeEnd = ends[1]
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, STDERR_FILENO)
        if let directory {
            posix_spawn_file_actions_addchdir_np(&actions, directory)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in 1..<NSIG where signal != SIGKILL && signal != SIGSTOP {
            sigaddset(&defaults, signal)
        }
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setpgroup(&attributes, 0)
        // CLOEXEC_DEFAULT: the child gets only the three descriptors set up above.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(writeEnd)
        guard result == 0 else {
            close(readEnd)
            throw LaunchError(code: result, what: "Could not start \(executable)")
        }
        return Child(pid: pid, outputFD: readEnd)
    }

    /// Waits for the process to end, off the calling thread.
    public static func waitForExit(_ pid: pid_t) async -> ExitStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                continuation.resume(returning: ExitStatus(waitStatus: status))
            }
        }
    }
}

/// Reads a pipe as data arrives and can be told to stop before the pipe closes.
final class PipeReader: @unchecked Sendable {
    private let source: DispatchSourceRead

    init(fd: Int32, onData: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable () -> Void) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "cc.mishri.scheduler.output"))
        self.source = source
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                onData(Data(buffer[0..<count]))
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                source.cancel()
            }
        }
        source.setCancelHandler {
            close(fd)
            onEnd()
        }
        source.resume()
    }

    /// Stops reading. Safe to call more than once.
    func cancel() { source.cancel() }
}

/// Turns a script into the command line that runs it.
public enum ScriptCommand {
    public struct Command: Equatable, Sendable {
        public var executable: String
        public var arguments: [String]
    }

    /// - Parameter loginShell: run through the user's login shell, so the script sees the same PATH as in Terminal.
    /// - Parameter arguments: passed to the script after its path, each one as it is.
    public static func make(script: URL, arguments: [String] = [], loginShell: Bool, shell: String? = nil) -> Command {
        let direct = directArguments(script) + arguments
        guard loginShell else {
            return Command(executable: direct[0], arguments: Array(direct.dropFirst()))
        }
        // "$@" keeps every argument intact whatever characters the path contains.
        return Command(
            executable: usableShell(shell ?? userShell()),
            arguments: ["-l", "-c", "exec \"$@\"", "scheduler"] + direct
        )
    }

    /// A program or a script with a "#!" line that is executable runs as itself. A script that is not
    /// executable runs with the interpreter its "#!" line names. Text with no "#!" line runs with sh.
    static func directArguments(_ script: URL) -> [String] {
        let path = script.path
        let executable = FileManager.default.isExecutableFile(atPath: path)
        if let interpreter = interpreter(of: script) {
            return executable ? [path] : interpreter + [path]
        }
        return executable && isProgram(script) ? [path] : ["/bin/sh", path]
    }

    /// True for a compiled program (Mach-O, thin or universal).
    static func isProgram(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let magic = head.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return [0xFEED_FACE, 0xFEED_FACF, 0xCEFA_EDFE, 0xCFFA_EDFE, 0xCAFE_BABE, 0xBEBA_FECA].contains(magic)
    }

    static func interpreter(of script: URL) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: script) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 512), head.starts(with: [0x23, 0x21]) else { return nil }
        let line = String(decoding: head, as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let parts = line.dropFirst(2).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return parts.isEmpty ? nil : parts
    }

    static func userShell() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty { return shell }
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell { return String(cString: shell) }
        return "/bin/zsh"
    }

    /// Only shells that understand `-l -c 'exec "$@"'` are used; anything else falls back to zsh.
    static func usableShell(_ shell: String) -> String {
        let known: Set<String> = ["zsh", "bash", "sh", "ksh", "dash"]
        let name = URL(fileURLWithPath: shell).lastPathComponent
        return known.contains(name) && FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh"
    }
}
