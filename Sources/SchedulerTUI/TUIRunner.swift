import Darwin
import Foundation
import Observation
import SchedulerControl
import SchedulerCore

/// Joins the screens to a real terminal: draws when something changes, passes on keys and clicks,
/// hands the terminal to an editor and takes it back.
@MainActor
public final class TUIRunner {
    public let app: TUIApp
    public let terminal: Terminal
    private var scheduled = false
    private var clock: DispatchSourceTimer?
    public var environment = ProcessInfo.processInfo.environment

    public init(app: TUIApp, terminal: Terminal) {
        self.app = app
        self.terminal = terminal
    }

    public func start() {
        app.colorless = terminal.depth == .none
        app.palette = Palette.detect(environment)
        app.onNeedsDisplay = { [weak self] in self?.schedule() }
        app.onRedrawAll = { [weak self] in
            self?.terminal.invalidate()
            self?.schedule()
        }
        app.externalEditor = Self.editorCommand(ProcessInfo.processInfo.environment)
        app.copyText = { text in Self.run("/usr/bin/pbcopy", [], input: text) }
        app.pasteText = { Self.output("/usr/bin/pbpaste", []) }
        app.reveal = { url in Self.run("/usr/bin/open", ["-R", url.path]) }
        app.openInEditor = { [weak self] url in self?.edit(url) }
        terminal.onEvent = { [weak self] event in
            self?.app.handle(event)
            self?.schedule()
        }
        terminal.onResize = { [weak self] in self?.schedule() }
        terminal.onCaughtUp = { [weak self] in self?.schedule() }
        // Asked to end from outside: there is nobody to ask, so it ends.
        terminal.onTerminate = { [weak self] in self?.app.onQuit?() }
        terminal.enter()
        terminal.setTitle("Scheduler")
        // The clocks on screen ("in 6 min", a run's seconds) move on their own.
        let clock = DispatchSource.makeTimerSource(queue: .main)
        clock.schedule(deadline: .now() + 1, repeating: 1)
        clock.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.schedule() } }
        clock.resume()
        self.clock = clock
        draw()
    }

    public func stop() {
        clock?.cancel()
        clock = nil
        terminal.leave()
    }

    /// Draws soon, once, however many things asked.
    public func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled = false
                self?.draw()
            }
        }
    }

    private func draw() {
        guard terminal.isActive else { return }
        let size = terminal.size
        // Whatever the screens read while drawing asks for a new drawing when it changes.
        let frame = withObservationTracking {
            app.render(width: size.width, height: size.height)
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.schedule() } }
        }
        terminal.show(frame)
    }

    /// The editor named by `$VISUAL` or `$EDITOR`, as a command line. Nil when neither is set.
    public static func editorCommand(_ environment: [String: String]) -> String? {
        for name in ["VISUAL", "EDITOR"] {
            if let value = environment[name]?.trimmingCharacters(in: .whitespaces), !value.isEmpty { return value }
        }
        return nil
    }

    /// Opens a file in the person's editor. An editor that works in the terminal gets the terminal
    /// until it ends; the jobs carry on meanwhile.
    private func edit(_ url: URL) {
        guard let command = Self.editorCommand(environment) else {
            // No editor named: the app that opens text files.
            Self.run("/usr/bin/open", ["-t", url.path])
            return
        }
        terminal.leave()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The command may carry options ("code --wait"); the file goes in as an argument, not as text.
        process.arguments = ["-c", command + " \"$1\"", "sh", url.path]
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.resume() } }
        }
        do {
            try process.run()
        } catch {
            resume()
            app.model.alertMessage = "The editor could not be opened. \(error.localizedDescription)"
        }
    }

    private func resume() {
        terminal.enter()
        app.model.refreshFromDisk()
        schedule()
    }

    /// What a short command prints. For the clipboard, which answers at once.
    private static func output(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String], input: String? = nil) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = input == nil ? nil : Pipe()
        process.standardInput = pipe ?? FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        if let pipe, let input {
            pipe.fileHandleForWriting.write(Data(input.utf8))
            try? pipe.fileHandleForWriting.close()
        }
        return true
    }
}
