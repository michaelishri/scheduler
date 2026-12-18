import Darwin
import Foundation

/// What the terminal was like before it was taken over, kept where a signal handler can reach it.
private nonisolated(unsafe) var savedAttributes = termios()
private nonisolated(unsafe) var attributesAreSaved = false
private nonisolated(unsafe) var terminalIsTaken = false
/// The input's flags before reads were made not to wait. Input and output are often one open file,
/// so leaving them changed would hand the shell a terminal that does not wait either.
private nonisolated(unsafe) var savedFlags: Int32 = -1
/// The same for the output, when it is an open file of its own.
private nonisolated(unsafe) var savedOutputFlags: Int32 = -1
/// Everything that undoes `Terminal.enter`: mouse, paste marks, cursor, the other screen.
private let restoreBytes: [UInt8] = Array("\u{1B}[?2026l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l".utf8)
private nonisolated(unsafe) var restorePointer: UnsafeMutablePointer<UInt8>?

/// Gives the terminal back: only calls that are safe inside a signal handler.
private func restoreTerminalNow() {
    guard terminalIsTaken else { return }
    terminalIsTaken = false
    if let restorePointer { _ = write(STDOUT_FILENO, restorePointer, restoreBytes.count) }
    if attributesAreSaved { tcsetattr(STDIN_FILENO, TCSANOW, &savedAttributes) }
    if savedFlags != -1 { _ = fcntl(STDIN_FILENO, F_SETFL, savedFlags) }
    if savedOutputFlags != -1 { _ = fcntl(STDOUT_FILENO, F_SETFL, savedOutputFlags) }
}

/// Bytes on their way to the terminal. The terminal takes them at its own speed, and nothing here
/// waits for it: this program may be the one running the jobs, and a terminal that has stopped
/// reading (a stalled connection, a window that is not being drawn) must not stop them.
struct OutputBacklog {
    enum Outcome: Equatable {
        /// Everything went.
        case empty
        /// The terminal takes no more for now.
        case waiting
        /// The terminal is gone.
        case failed
    }

    private(set) var bytes: [UInt8] = []
    var isEmpty: Bool { bytes.isEmpty }
    var count: Int { bytes.count }

    mutating func add(_ text: String) { bytes.append(contentsOf: text.utf8) }

    /// Writes what the terminal takes now. `write` is given what is left and answers as `write(2)`
    /// does: how many bytes went, or -1 with `errno` saying why none did.
    mutating func drain(_ write: (UnsafeRawBufferPointer) -> Int) -> Outcome {
        while !bytes.isEmpty {
            let count = bytes.withUnsafeBytes { write($0) }
            if count > 0 {
                bytes.removeFirst(min(count, bytes.count))
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                return .waiting
            } else {
                bytes = []
                return .failed
            }
        }
        return .empty
    }
}

/// The terminal the program runs in: taken over for the screens, and given back however the program ends.
@MainActor
public final class Terminal {
    public enum Failure: Error, CustomStringConvertible {
        case notATerminal

        public var description: String { "scheduler needs a terminal: its input and output must not be redirected." }
    }

    public private(set) var isActive = false
    /// Called with each key, click and paste.
    public var onEvent: ((Event) -> Void)?
    /// Called when the window changes size.
    public var onResize: (() -> Void)?
    /// Called when the program is asked to end from outside (the window closing, `kill`).
    public var onTerminate: (() -> Void)?
    /// Called when the terminal has taken everything, after a frame was left out because it had not.
    public var onCaughtUp: (() -> Void)?

    private var backlog = OutputBacklog()
    private var writer: DispatchSourceWrite?
    /// A frame came while the terminal was behind. The newest one is drawn when it has caught up.
    private var skippedFrame = false

    private var parser = InputParser()
    private var input: DispatchSourceRead?
    private var signals: [DispatchSourceSignal] = []
    private var flush: DispatchWorkItem?
    private var last: Frame?
    public let depth: ColorDepth

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else { throw Failure.notATerminal }
        depth = ColorDepth.detect(environment)
    }

    public var size: (width: Int, height: Int) {
        var window = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &window) == 0, window.ws_col > 0, window.ws_row > 0 else { return (80, 24) }
        return (Int(window.ws_col), Int(window.ws_row))
    }

    /// Takes the terminal over: its other screen, keys one at a time, the mouse, pastes as one piece.
    public func enter() {
        guard !isActive else { return }
        if !attributesAreSaved {
            tcgetattr(STDIN_FILENO, &savedAttributes)
            attributesAreSaved = true
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: restoreBytes.count)
            pointer.initialize(from: restoreBytes, count: restoreBytes.count)
            restorePointer = pointer
            atexit { restoreTerminalNow() }
            // A crash still gives the terminal back before the program dies.
            for signal in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
                var action = sigaction()
                action.__sigaction_u.__sa_handler = { number in
                    restoreTerminalNow()
                    Darwin.signal(number, SIG_DFL)
                    raise(number)
                }
                sigaction(signal, &action, nil)
            }
        }
        var raw = savedAttributes
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSANOW, &raw)
        terminalIsTaken = true
        isActive = true
        last = nil
        // The other screen, no cursor, clicks and drags as numbers, pastes between marks, and
        // "what is your background colour?".
        send("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h\u{1B}[?2004h\u{1B}]11;?\u{1B}\\")
        listen()
    }

    /// Gives the terminal back as it was. The screens can be shown again with `enter()`.
    public func leave() {
        guard isActive else { return }
        isActive = false
        input?.cancel()
        input = nil
        flush?.cancel()
        signals.forEach { $0.cancel() }
        signals = []
        _ = parser.flush()
        // What is still on its way goes first, for a moment at most: a terminal that takes nothing
        // must not keep the program from ending.
        let limit = Date().addingTimeInterval(1)
        while drain() == .waiting, Date() < limit {
            var descriptor = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
            _ = poll(&descriptor, 1, 50)
        }
        writer?.cancel()
        writer = nil
        backlog = OutputBacklog()
        skippedFrame = false
        restoreTerminalNow()
    }

    private func listen() {
        if savedFlags == -1 { savedFlags = fcntl(STDIN_FILENO, F_GETFL) }
        // Writes must not wait either. Usually that is the same open file as the input; when it is
        // not, it is set, and put back, on its own.
        let outputFlags = fcntl(STDOUT_FILENO, F_GETFL)
        if savedOutputFlags == -1 { savedOutputFlags = outputFlags }
        if outputFlags != -1 { _ = fcntl(STDOUT_FILENO, F_SETFL, outputFlags | O_NONBLOCK) }
        _ = fcntl(STDIN_FILENO, F_SETFL, savedFlags | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        source.resume()
        input = source

        watch(SIGWINCH) { [weak self] in
            self?.last = nil
            self?.onResize?()
        }
        for signal in [SIGTERM, SIGHUP, SIGINT] {
            watch(signal) { [weak self] in self?.onTerminate?() }
        }
    }

    private func watch(_ number: Int32, _ action: @escaping @MainActor () -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { action() } }
        source.setCancelHandler { signal(number, SIG_DFL) }
        source.resume()
        signals.append(source)
    }

    private func read() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
            guard count > 0 else {
                // The terminal went away: nothing more will ever come.
                if count == 0 || (errno != EAGAIN && errno != EINTR) { onTerminate?() }
                break
            }
            flush?.cancel()
            for event in parser.feed(buffer[..<count]) { onEvent?(event) }
            if count < buffer.count { break }
        }
        guard parser.isPending else { return }
        // An Escape with nothing after it for a moment is the Escape key.
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for event in self.parser.flush() { self.onEvent?(event) }
            }
        }
        flush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40), execute: item)
    }

    /// Shows a frame, sending only what differs from the one shown before.
    public func show(_ frame: Frame) {
        guard isActive else { return }
        // The terminal is behind: this frame is left out rather than queued behind the others, and
        // the newest one is drawn when it has caught up.
        guard backlog.isEmpty else {
            skippedFrame = true
            return
        }
        let text = frame.output(after: last, depth: depth)
        last = frame
        guard !text.isEmpty else { return }
        // Shown in one go where the terminal can, so a half-drawn frame is never seen.
        send("\u{1B}[?2026h" + text + "\u{1B}[?2026l")
    }

    /// The next frame is drawn in full.
    public func invalidate() { last = nil }

    /// Sends text to the terminal: now as far as it takes it, the rest as it makes room.
    public func send(_ text: String) {
        backlog.add(text)
        drain()
    }

    @discardableResult
    private func drain() -> OutputBacklog.Outcome {
        let outcome = backlog.drain { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        switch outcome {
        case .waiting:
            guard writer == nil, isActive else { break }
            let source = DispatchSource.makeWriteSource(fileDescriptor: STDOUT_FILENO, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { _ = self?.drain() }
            }
            source.resume()
            writer = source
        case .empty, .failed:
            writer?.cancel()
            writer = nil
            if skippedFrame, outcome == .empty {
                skippedFrame = false
                onCaughtUp?()
            }
        }
        return outcome
    }

    /// The title of the terminal's window or tab.
    public func setTitle(_ title: String) {
        let clean = String(title.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        send("\u{1B}]2;\(clean)\u{1B}\\")
    }
}
