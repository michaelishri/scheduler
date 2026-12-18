// scheduler: Scheduler in the terminal.
//
// It shows the same jobs as the app. When the app (or another copy of this) is open it shows what
// that copy is doing and asks it to act; when nothing else is open it runs the jobs itself for as
// long as it stays open.

import Darwin
import Foundation
import SchedulerControl
import SchedulerCore
import SchedulerTUI

/// The app this command sits inside (Scheduler.app/Contents/MacOS/scheduler-tui), if it does.
func enclosingApp() -> URL? {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

/// The app's version when this is the copy inside it; otherwise it is a build of its own.
let version: String = {
    guard let app = enclosingApp(),
          let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
          let version = info["CFBundleShortVersionString"] as? String else { return "dev" }
    return version
}()

let usage = """
Scheduler in the terminal: the same jobs as the app, with the same pages.

Usage: scheduler [--version] [--help]

When the Scheduler app is open, this shows what it is doing and asks it to act.
When nothing else is open, this runs the jobs itself for as long as it stays open.
Press ? inside for the keys.
"""

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--version") || arguments.contains("-v") {
    print("scheduler \(version)")
    exit(0)
}
if arguments.contains("--help") || arguments.contains("-h") {
    print(usage)
    exit(0)
}
if let unknown = arguments.first {
    FileHandle.standardError.write(Data("scheduler: \(unknown) is not something it knows.\n\n\(usage)\n".utf8))
    exit(2)
}

MainActor.assumeIsolated {
    let terminal: Terminal
    do {
        terminal = try Terminal()
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }

    let locations = Engine.Locations.standard
    let environment = ProcessInfo.processInfo.environment
    let throwaway = !(environment["SCHEDULER_HOME"] ?? "").isEmpty
    let defaults = UserDefaults(suiteName: MCPAccess.preferencesDomain) ?? .standard
    let settings = AppSettings(defaults: defaults)
    let me = Participant(kind: OwnerLock.terminal, version: version)
    let path = MCPAccess(support: locations.support).controlSocketPath

    let keeper = SessionKeeper(lock: OwnerLock(support: locations.support), path: path, me: me) { lock in
        let engine = Engine(locations: locations)
        if throwaway {
            // A throwaway home keeps what it deletes to itself, not in the real Trash.
            let trash = locations.support.deletingLastPathComponent().appendingPathComponent("trash")
            engine.jobs.trash = { url in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                let target = trash.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: target)
            }
        }
        return LocalSession(engine: engine, lock: lock, me: me, controlPath: path)
    }
    let model = TUIModel(keeper: keeper, settings: settings, locations: locations, version: version)
    let app = TUIApp(model: model)
    // The command MCP clients launch sits beside this one, in the app or in a build folder.
    if let beside = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("scheduler-mcp"),
       FileManager.default.isExecutableFile(atPath: beside.path) {
        app.mcpCommandPath = beside.path
    }
    let runner = TUIRunner(app: app, terminal: terminal)

    app.onQuit = {
        runner.stop()
        keeper.stop()
        exit(0)
    }
    keeper.start()
    runner.start()
}

// The main thread itself serves the main queue. `dispatchMain()` would hand the queue to another
// thread, and parts of Foundation wait for "the main thread": saving a preference tells its
// observers there, and would wait for ever. The timer only keeps the run loop from ending.
Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in }
RunLoop.main.run()
