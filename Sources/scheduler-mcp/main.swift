// scheduler-mcp: the command an MCP client launches to reach Scheduler.
//
// It speaks no MCP itself. It joins its standard input and output to the running app's socket, and
// the app answers. If Scheduler is not open it is opened first, hidden; if MCP is switched off in
// Scheduler's settings, it says so and stops.

import AppKit
import Darwin
import Foundation
import SchedulerCore

func say(_ text: String) {
    FileHandle.standardError.write(Data("scheduler-mcp: \(text)\n".utf8))
}

/// Copies everything from one descriptor to another until the first ends or either fails.
func copy(from source: Int32, to target: Int32) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = read(source, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return }
        var sent = 0
        while sent < count {
            let wrote = buffer.withUnsafeBytes { write(target, $0.baseAddress! + sent, count - sent) }
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { return }
            sent += wrote
        }
    }
}

/// The app this command sits inside (Scheduler.app/Contents/MacOS/scheduler-mcp), if it does.
func enclosingApp() -> URL? {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

/// A throwaway home for trying things out, when one is in use.
let throwawayHome = ProcessInfo.processInfo.environment["SCHEDULER_HOME"].flatMap { $0.isEmpty ? nil : $0 }

/// Opens Scheduler without bringing it forward or showing its window.
func openScheduler() {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    var arguments = ["-g", "-j"]
    // A throwaway home goes along, to a copy of the app of its own: the one already open, if any, is
    // the person's real one.
    if let throwawayHome {
        arguments += ["-n", "--env", "SCHEDULER_HOME=\(throwawayHome)"]
    }
    if let app = enclosingApp() {
        arguments.append(app.path)
    } else {
        arguments += ["-b", MCPAccess.appPreferencesDomain]
    }
    open.arguments = arguments
    open.standardOutput = FileHandle.nullDevice
    open.standardError = FileHandle.nullDevice
    try? open.run()
    open.waitUntilExit()
}

let arguments = CommandLine.arguments.dropFirst()
if arguments.contains("--help") || arguments.contains("-h") {
    print(
        """
        scheduler-mcp connects an MCP client to Scheduler.

        Give this command to your MCP client as a stdio server; it takes no arguments.
        Scheduler must allow it: Settings, MCP, “Allow agents to connect”.
        """)
    exit(0)
}
guard arguments.isEmpty else {
    say("unknown argument: \(arguments.joined(separator: " ")). It takes none; see --help.")
    exit(64)
}

let path = MCPAccess.standard.socketPath
var connection = MCPAccess.connect(to: path)
if connection == nil {
    let allowed = UserDefaults(suiteName: MCPAccess.preferencesDomain)?.bool(forKey: MCPAccess.enabledKey) ?? false
    guard allowed else {
        say("MCP is switched off in Scheduler. Turn on “Allow agents to connect” in Scheduler’s Settings, under MCP.")
        exit(1)
    }
    let running = throwawayHome == nil
        && !NSRunningApplication.runningApplications(withBundleIdentifier: MCPAccess.appPreferencesDomain).isEmpty
    if !running { openScheduler() }
    // It needs a moment to start listening; longer when it had to be opened first.
    let deadline = Date().addingTimeInterval(running ? 5 : 20)
    while connection == nil, Date() < deadline {
        usleep(200_000)
        connection = MCPAccess.connect(to: path)
    }
}
guard let socket = connection else {
    say("Scheduler did not answer at \(path). Check that it is open and that MCP is on in its Settings.")
    exit(1)
}

// A client that goes away mid-write should end this quietly, not kill it.
signal(SIGPIPE, SIG_IGN)

// What the app says goes to the client. When the app closes the connection, there is nothing more to do.
let answers = Thread {
    copy(from: socket, to: STDOUT_FILENO)
    exit(0)
}
answers.start()

// What the client says goes to the app.
copy(from: STDIN_FILENO, to: socket)
// The client has finished: tell the app, and give it a moment to send what it still has.
shutdown(socket, SHUT_WR)
sleep(5)
exit(0)
