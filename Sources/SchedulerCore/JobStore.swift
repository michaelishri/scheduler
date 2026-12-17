import Foundation
import Observation

/// One job file as the app sees it.
public struct JobEntry: Identifiable, Equatable, Sendable {
    public let id: String
    /// The settings in force: the file's, or the last valid ones while the file is broken.
    public var job: Job
    /// The text of the file on disk right now.
    public var fileText: String
    /// Set while the file on disk cannot be read as a job.
    public var error: JobFileError?
    /// False when the file is broken and no earlier valid version is known, so the job cannot run.
    public var hasValidSettings: Bool

    public var fileName: String { id + ".yaml" }
}

/// The folder of job files: one YAML file per job, file name = job id.
@MainActor
@Observable
public final class JobStore {
    public private(set) var entries: [JobEntry] = []
    public let directory: URL
    /// Called after the set of jobs or any job's settings changed.
    @ObservationIgnored public var didChange: (() -> Void)?
    /// How a deleted job file is disposed of. The default moves it to the Trash.
    @ObservationIgnored public var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    @ObservationIgnored private let cacheDirectory: URL
    @ObservationIgnored private let files = FileManager.default
    @ObservationIgnored private var watcher: DirectoryWatcher?

    /// - Parameters:
    ///   - directory: where the job files live.
    ///   - cacheDirectory: where the last valid copy of each file is kept, for use while a file is broken.
    public init(directory: URL, cacheDirectory: URL) {
        self.directory = directory
        self.cacheDirectory = cacheDirectory
    }

    public func entry(_ id: String) -> JobEntry? { entries.first { $0.id == id } }

    public var jobs: [Job] { entries.filter(\.hasValidSettings).map(\.job) }

    public func fileURL(for id: String) -> URL { directory.appendingPathComponent(id + ".yaml") }

    // MARK: Loading

    /// Reads the folder again and applies whatever changed.
    public func reload() {
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = ((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }

        var next: [JobEntry] = []
        var seen: Set<String> = []
        for url in urls {
            let id = url.deletingPathExtension().lastPathComponent
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                let previous = entry(id)
                next.append(JobEntry(
                    id: id, job: previous?.job ?? cached(id) ?? Self.placeholder(id), fileText: previous?.fileText ?? "",
                    error: JobFileError(line: nil, message: "The file could not be read as text."),
                    hasValidSettings: previous?.hasValidSettings ?? (cached(id) != nil)
                ))
                continue
            }
            if let previous = entry(id), previous.fileText == text {
                next.append(previous)
                continue
            }
            next.append(parse(id: id, text: text, previous: entry(id)))
        }
        for gone in Set(entries.map(\.id)).subtracting(seen) { removeCache(gone) }

        next.sort { ($0.job.name.lowercased(), $0.id) < ($1.job.name.lowercased(), $1.id) }
        if next != entries {
            entries = next
            didChange?()
        }
    }

    private func parse(id: String, text: String, previous: JobEntry?) -> JobEntry {
        do {
            let job = try JobFile.decode(text, id: id)
            writeCache(id, text: text)
            return JobEntry(id: id, job: job, fileText: text, error: nil, hasValidSettings: true)
        } catch {
            let problem = error as? JobFileError ?? JobFileError(line: nil, message: "The file could not be read.")
            let lastValid = (previous?.hasValidSettings == true ? previous?.job : nil) ?? cached(id)
            return JobEntry(
                id: id, job: lastValid ?? Self.placeholder(id), fileText: text,
                error: problem, hasValidSettings: lastValid != nil
            )
        }
    }

    private nonisolated static func placeholder(_ id: String) -> Job {
        Job(id: id, name: id, run: "", schedule: .every(minutes: 60), enabled: false)
    }

    // MARK: Watching

    /// Reloads automatically when files in the folder change outside the app.
    public func startWatching() {
        guard watcher == nil else { return }
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let watcher = DirectoryWatcher(paths: [directory.path]) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
        watcher.start()
        self.watcher = watcher
    }

    public func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    // MARK: Changes made in the app

    /// Writes a job's settings to its file.
    public func update(_ job: Job) throws {
        let text = JobFile.encode(job)
        if let existing = entry(job.id), existing.fileText == text, existing.error == nil { return }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: fileURL(for: job.id), atomically: true, encoding: .utf8)
        writeCache(job.id, text: text)
        var next = entries.filter { $0.id != job.id }
        next.append(JobEntry(id: job.id, job: job, fileText: text, error: nil, hasValidSettings: true))
        next.sort { ($0.job.name.lowercased(), $0.id) < ($1.job.name.lowercased(), $1.id) }
        entries = next
        didChange?()
    }

    /// Creates a new job file with a free id made from the name.
    @discardableResult
    public func create(name: String = "New job") throws -> Job {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = Self.slug(name)
        var id = base
        var counter = 2
        while entry(id) != nil || files.fileExists(atPath: fileURL(for: id).path) {
            id = "\(base)-\(counter)"
            counter += 1
        }
        let job = Job(id: id, name: name, run: "", schedule: .every(minutes: 60), enabled: true)
        try update(job)
        return job
    }

    /// Moves the job's file to the Trash.
    public func delete(_ id: String) throws {
        let url = fileURL(for: id)
        if files.fileExists(atPath: url.path) {
            try trash(url)
        }
        removeCache(id)
        if entries.contains(where: { $0.id == id }) {
            entries.removeAll { $0.id == id }
            didChange?()
        }
    }

    /// Replaces a broken file with the last valid settings.
    public func restoreLastValid(_ id: String) throws {
        guard let entry = entry(id), entry.error != nil, entry.hasValidSettings else { return }
        try update(entry.job)
    }

    /// "Renew certificates" becomes "renew-certificates".
    public nonisolated static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let pieces = folded.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        let slug = pieces.joined(separator: "-")
        return slug.isEmpty ? "job" : String(slug.prefix(60))
    }

    // MARK: Last valid copies

    private func cacheURL(_ id: String) -> URL { cacheDirectory.appendingPathComponent(id + ".yaml") }

    private func cached(_ id: String) -> Job? {
        guard let text = try? String(contentsOf: cacheURL(id), encoding: .utf8) else { return nil }
        return try? JobFile.decode(text, id: id)
    }

    private func writeCache(_ id: String, text: String) {
        try? files.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? text.write(to: cacheURL(id), atomically: true, encoding: .utf8)
    }

    private func removeCache(_ id: String) {
        try? files.removeItem(at: cacheURL(id))
    }
}
