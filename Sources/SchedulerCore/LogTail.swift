import Darwin
import Foundation
import Observation

/// Reads a run's log, and keeps reading as it grows.
///
/// The copy of Scheduler that runs a job writes its output to the run's log as it arrives
/// (`RunStore.logURL`). Any copy, that one included, shows the output by reading the log with this.
@MainActor
@Observable
public final class LogTail {
    public let url: URL
    /// Everything read so far.
    public private(set) var text = ""
    /// True once the log has been opened. False while there is no such file.
    public private(set) var isOpen = false

    /// Called with each piece as it is read, for a view that keeps its own lines.
    @ObservationIgnored public var onAppend: (@MainActor (String) -> Void)?

    @ObservationIgnored private var descriptor: Int32 = -1
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var chunker = UTF8Chunker()
    @ObservationIgnored private var following = false
    /// How much of the file has been read, so a second opening carries on from there.
    @ObservationIgnored private var consumed: off_t = 0

    public init(url: URL) {
        self.url = url
    }

    deinit {
        // The descriptor is closed by the source's cancel handler; without a source, here.
        if let source { source.cancel() } else if descriptor >= 0 { close(descriptor) }
        timer?.cancel()
    }

    /// Reads what is there, then follows the file as it grows until `stop()` or `finish()`.
    public func start() {
        guard !following else { return }
        following = true
        open()
        // The file-change notice is the fast path. The slow look covers a file that appears late and
        // file systems that do not send notices.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readNow() } }
        timer.resume()
        self.timer = timer
    }

    /// Reads whatever has been written since the last look.
    public func readNow() {
        if descriptor < 0 { open() }
        guard descriptor >= 0 else { return }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            consumed += off_t(count)
            collected.append(buffer, count: count)
        }
        guard !collected.isEmpty else { return }
        append(chunker.decode(collected))
    }

    /// The run has ended: reads the rest and stops following.
    public func finish() {
        readNow()
        append(chunker.flush())
        stop()
    }

    public func stop() {
        following = false
        timer?.cancel()
        timer = nil
        if let source {
            source.cancel()
            self.source = nil
            descriptor = -1
        } else if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
    }

    private func append(_ piece: String) {
        guard !piece.isEmpty else { return }
        text += piece
        onAppend?(piece)
    }

    private func open() {
        guard descriptor < 0 else { return }
        let opened = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard opened >= 0 else { return }
        descriptor = opened
        isOpen = true
        lseek(opened, consumed, SEEK_SET)
        if following { watch(opened) }
        readNow()
    }

    private func watch(_ descriptor: Int32) {
        let source = Self.makeSource(descriptor) { [weak self] in self?.readNow() }
        source.resume()
        self.source = source
    }

    /// Built away from the main actor, so the handlers are plain closures that hop to it themselves.
    private nonisolated static func makeSource(_ descriptor: Int32, changed: @escaping @MainActor @Sendable () -> Void) -> DispatchSourceFileSystemObject {
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { changed() } }
        source.setCancelHandler { close(descriptor) }
        return source
    }
}
