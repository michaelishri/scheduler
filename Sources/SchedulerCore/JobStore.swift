import Foundation
import Observation

/// One job as the app sees it.
public struct JobEntry: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    /// The settings in force: the file's, or the last valid ones while the file is broken.
    public var job: Job
    /// The group this job is in, or nil for a job on its own.
    public var groupID: String?
    /// The name of the file the job lives in: its own, or its group's.
    public var fileName: String
    /// Set while that file cannot be read.
    public var error: JobFileError?
    /// False when the file is broken and no earlier valid version is known, so the job cannot run.
    public var hasValidSettings: Bool
}

/// One group of jobs as the app sees it.
public struct GroupEntry: Identifiable, Equatable, Sendable, Codable {
    /// The group file's name without ".yaml".
    public let id: String
    public var name: String
    /// The group's jobs in run order.
    public var jobIDs: [String]
    public var fileName: String
    /// Set while the file on disk cannot be read as a group.
    public var error: JobFileError?
    /// False when the file is broken and no earlier valid version is known.
    public var hasValidSettings: Bool
}

/// Why a change to the job files could not be made.
public struct JobStoreError: LocalizedError, Equatable, Sendable {
    public var message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}

/// The folder of job files. A file holds either one job on its own, or a group of jobs in run order.
@MainActor
@Observable
public final class JobStore {
    /// Every job: each group's jobs in run order (groups by name), then the jobs on their own by name.
    public private(set) var entries: [JobEntry] = []
    /// The groups, by name.
    public private(set) var groups: [GroupEntry] = []
    public let directory: URL
    /// Called after the set of jobs or groups, or any of their settings, changed.
    @ObservationIgnored public var didChange: (() -> Void)?
    /// How a deleted file is disposed of. The default moves it to the Trash.
    @ObservationIgnored public var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// One file in the folder.
    private struct FileState: Equatable {
        var id: String
        var url: URL
        /// The text of the file on disk right now.
        var text: String
        /// What the app goes by: the file's contents, or the last valid ones while the file is broken.
        var document: JobDocument
        var error: JobFileError?
        var hasValid: Bool
    }

    @ObservationIgnored private var states: [String: FileState] = [:]
    @ObservationIgnored private let cacheDirectory: URL
    /// Remembers the highest SCH- number handed out, so a deleted job's number is not given again.
    @ObservationIgnored private let counterURL: URL?
    @ObservationIgnored private let files = FileManager.default
    @ObservationIgnored private var watcher: DirectoryWatcher?

    /// - Parameters:
    ///   - directory: where the job files live.
    ///   - cacheDirectory: where the last valid copy of each file is kept, for use while a file is broken.
    ///   - counterURL: where the last number given to a new job is kept. Without one, numbers follow on
    ///     from the highest in the folder.
    public init(directory: URL, cacheDirectory: URL, counterURL: URL? = nil) {
        self.directory = directory
        self.cacheDirectory = cacheDirectory
        self.counterURL = counterURL
    }

    public func entry(_ id: String) -> JobEntry? { entries.first { $0.id == id } }

    public func group(_ id: String) -> GroupEntry? { groups.first { $0.id == id } }

    /// The jobs of one group, in run order.
    public func entries(in groupID: String) -> [JobEntry] { entries.filter { $0.groupID == groupID } }

    /// The jobs that are in no group, by name.
    public var looseEntries: [JobEntry] { entries.filter { $0.groupID == nil } }

    public var jobs: [Job] { entries.filter(\.hasValidSettings).map(\.job) }

    /// The file that holds a job or a group. `id` may be a job's id or a group's.
    public func fileURL(for id: String) -> URL {
        let file = Job.fileID(of: id)
        return states[file]?.url ?? directory.appendingPathComponent(file + ".yaml")
    }

    // MARK: Loading

    /// Reads the folder again and applies whatever changed.
    public func reload() {
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = ((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var next: [String: FileState] = [:]
        for url in urls {
            let id = url.deletingPathExtension().lastPathComponent
            guard !id.isEmpty, next[id] == nil else { continue }
            let previous = states[id]
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                let lastValid = (previous?.hasValid == true ? previous?.document : nil) ?? cached(id)
                next[id] = FileState(
                    id: id, url: url, text: previous?.text ?? "",
                    document: lastValid ?? Self.placeholder(id, group: false),
                    error: JobFileError(line: nil, message: "The file could not be read as text."),
                    hasValid: lastValid != nil
                )
                continue
            }
            if let previous, previous.text == text, previous.url == url {
                next[id] = previous
                continue
            }
            next[id] = parse(id: id, url: url, text: text, previous: previous)
        }
        for gone in Set(states.keys).subtracting(next.keys) { removeCache(gone) }
        apply(next)
    }

    private func parse(id: String, url: URL, text: String, previous: FileState?) -> FileState {
        do {
            let document = try JobFile.decodeDocument(text, id: id)
            writeCache(id, text: text)
            return FileState(id: id, url: url, text: text, document: document, error: nil, hasValid: true)
        } catch {
            let problem = error as? JobFileError ?? JobFileError(line: nil, message: "The file could not be read.")
            let lastValid = (previous?.hasValid == true ? previous?.document : nil) ?? cached(id)
            return FileState(
                id: id, url: url, text: text,
                document: lastValid ?? Self.placeholder(id, group: JobFile.looksLikeGroup(text)),
                error: problem, hasValid: lastValid != nil
            )
        }
    }

    /// What stands in for a file that has never been readable.
    private nonisolated static func placeholder(_ id: String, group: Bool) -> JobDocument {
        group
            ? .group(JobGroup(id: id, name: id))
            : .job(Job(id: id, name: id, run: "", schedule: .every(minutes: 60), enabled: false))
    }

    /// Takes a new picture of the folder and tells the app if anything it shows changed.
    private func apply(_ next: [String: FileState]) {
        states = next
        var groupList: [GroupEntry] = []
        var members: [String: [JobEntry]] = [:]
        var loose: [JobEntry] = []
        for state in next.values {
            let fileName = state.url.lastPathComponent
            switch state.document {
            case .job(let job):
                loose.append(JobEntry(
                    id: job.id, job: job, groupID: nil, fileName: fileName, error: state.error, hasValidSettings: state.hasValid
                ))
            case .group(let group):
                groupList.append(GroupEntry(
                    id: group.id, name: group.name, jobIDs: group.jobs.map(\.id), fileName: fileName,
                    error: state.error, hasValidSettings: state.hasValid
                ))
                members[group.id] = group.jobs.map { job in
                    JobEntry(id: job.id, job: job, groupID: group.id, fileName: fileName, error: state.error, hasValidSettings: state.hasValid)
                }
            }
        }
        groupList.sort { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        loose.sort { ($0.job.name.lowercased(), $0.id) < ($1.job.name.lowercased(), $1.id) }
        let all = groupList.flatMap { members[$0.id] ?? [] } + loose
        if all != entries || groupList != groups {
            entries = all
            groups = groupList
            didChange?()
        }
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

    /// Writes a file and takes its contents as the settings in force.
    private func save(_ document: JobDocument, id: String) throws {
        let text = JobFile.encode(document)
        if let existing = states[id], existing.text == text, existing.error == nil { return }
        let url = states[id]?.url ?? directory.appendingPathComponent(id + ".yaml")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        writeCache(id, text: text)
        var next = states
        next[id] = FileState(id: id, url: url, text: text, document: document, error: nil, hasValid: true)
        apply(next)
    }

    /// A group's settings in force, if it has any.
    private func validGroup(_ id: String) -> JobGroup? {
        guard let state = states[id], state.hasValid, case .group(let group) = state.document else { return nil }
        return group
    }

    private func requireGroup(_ id: String) throws -> JobGroup {
        guard let group = validGroup(id) else {
            throw JobStoreError("The group’s file cannot be read, so it cannot be changed here. Fix the file first.")
        }
        return group
    }

    /// A file id nothing else in the folder uses.
    /// The next id for a new job: SCH- and one more than any number used so far, in any file.
    private func nextJobID() -> String {
        var highest = counterURL
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        for state in states.values {
            switch state.document {
            case .job: highest = max(highest, Job.number(in: state.id) ?? 0)
            case .group(let group): highest = group.jobs.compactMap { Job.number(in: $0.id) }.reduce(highest, max)
            }
        }
        var number = highest + 1
        while files.fileExists(atPath: directory.appendingPathComponent("\(Job.numberedPrefix)\(number).yaml").path)
            || files.fileExists(atPath: directory.appendingPathComponent("\(Job.numberedPrefix)\(number).yml").path) {
            number += 1
        }
        if let counterURL {
            try? files.createDirectory(at: counterURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "\(number)\n".write(to: counterURL, atomically: true, encoding: .utf8)
        }
        return Job.numberedPrefix + String(number)
    }

    private func freeFileID(_ base: String) -> String {
        var id = base
        var counter = 2
        while states[id] != nil
            || files.fileExists(atPath: directory.appendingPathComponent(id + ".yaml").path)
            || files.fileExists(atPath: directory.appendingPathComponent(id + ".yml").path) {
            id = "\(base)-\(counter)"
            counter += 1
        }
        return id
    }

    /// Writes a job's settings to its file: its own, or its group's.
    public func update(_ job: Job) throws {
        guard let groupID = Job.groupID(of: job.id) else {
            try save(.job(job), id: job.id)
            return
        }
        var group = try requireGroup(groupID)
        guard let index = group.jobs.firstIndex(where: { $0.id == job.id }) else {
            throw JobStoreError("“\(job.name)” is no longer in its group.")
        }
        group.jobs[index] = job
        try save(.group(group), id: groupID)
    }

    /// Creates a new job, with the next SCH- id: on its own, in a new file named after the id, or at the end
    /// of a group. A job in a group starts with no schedule, since a group is usually run in order by hand.
    @discardableResult
    public func create(name: String = "New job", in groupID: String? = nil) throws -> Job {
        guard let groupID else {
            let job = Job(id: nextJobID(), name: name, run: "", schedule: .every(minutes: 60), enabled: true)
            try save(.job(job), id: job.id)
            return job
        }
        var group = try requireGroup(groupID)
        let local = nextJobID()
        let job = Job(id: Job.id(group: groupID, local: local), name: name, run: "", schedule: .manual, enabled: true)
        group.jobs.append(job)
        try save(.group(group), id: groupID)
        return job
    }

    /// Creates a new, empty group in its own file.
    @discardableResult
    public func createGroup(name: String = "New group") throws -> JobGroup {
        let group = JobGroup(id: freeFileID(JobFile.slug(name, fallback: "group")), name: name)
        try save(.group(group), id: group.id)
        return group
    }

    public func renameGroup(_ id: String, to name: String) throws {
        var group = try requireGroup(id)
        group.name = name
        try save(.group(group), id: id)
    }

    /// Removes a job. A job on its own has its file moved to the Trash; a job in a group is taken out of the group's file.
    public func delete(_ id: String) throws {
        if let groupID = Job.groupID(of: id) {
            var group = try requireGroup(groupID)
            group.jobs.removeAll { $0.id == id }
            try save(.group(group), id: groupID)
        } else {
            try trashFile(id)
        }
    }

    /// Moves a group's file, and so all its jobs, to the Trash.
    public func deleteGroup(_ id: String) throws {
        try trashFile(id)
    }

    private func trashFile(_ id: String) throws {
        let url = fileURL(for: id)
        if files.fileExists(atPath: url.path) {
            try trash(url)
        }
        forget(id)
    }

    private func forget(_ id: String) {
        removeCache(id)
        guard states[id] != nil else { return }
        var next = states
        next[id] = nil
        apply(next)
    }

    /// Puts a job at the end of a group, taking it out of where it was. Returns the job's new id.
    @discardableResult
    public func move(_ id: String, toGroup groupID: String) throws -> String {
        guard let entry = entry(id), entry.hasValidSettings else {
            throw JobStoreError("This job’s file cannot be read, so the job cannot be moved. Fix the file first.")
        }
        guard entry.groupID != groupID else { return id }
        var target = try requireGroup(groupID)
        var taken = Set(target.jobs.map { Job.localID(of: $0.id) })
        var job = entry.job
        job.id = Job.id(group: groupID, local: JobFile.free(Job.localID(of: id), taken: &taken))
        target.jobs.append(job)
        try save(.group(target), id: groupID)
        try removeAfterMove(id)
        return job.id
    }

    /// Takes a job out of its group and gives it a file of its own. Returns the job's new id.
    @discardableResult
    public func removeFromGroup(_ id: String) throws -> String {
        guard let entry = entry(id), entry.groupID != nil else { return id }
        guard entry.hasValidSettings else {
            throw JobStoreError("The group’s file cannot be read, so the job cannot be moved. Fix the file first.")
        }
        var job = entry.job
        job.id = freeFileID(Job.localID(of: id))
        try save(.job(job), id: job.id)
        try removeAfterMove(id)
        return job.id
    }

    /// The job now lives somewhere else, so its old place goes. Nothing is lost: an old file of its own is
    /// removed outright rather than left in the Trash.
    private func removeAfterMove(_ id: String) throws {
        if let groupID = Job.groupID(of: id) {
            var group = try requireGroup(groupID)
            group.jobs.removeAll { $0.id == id }
            try save(.group(group), id: groupID)
        } else {
            let url = fileURL(for: id)
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            forget(id)
        }
    }

    /// Changes a group's run order: the job at `from` ends up at `to`.
    public func reorder(_ groupID: String, from: Int, to: Int) throws {
        var group = try requireGroup(groupID)
        guard from != to, group.jobs.indices.contains(from), group.jobs.indices.contains(to) else { return }
        let job = group.jobs.remove(at: from)
        group.jobs.insert(job, at: to)
        try save(.group(group), id: groupID)
    }

    /// Replaces a broken file with the last valid settings. `id` may be a job's id or a group's.
    public func restoreLastValid(_ id: String) throws {
        let file = Job.fileID(of: id)
        guard let state = states[file], state.error != nil, state.hasValid else { return }
        try save(state.document, id: file)
    }

    /// "Renew certificates" becomes "renew-certificates".
    public nonisolated static func slug(_ name: String) -> String { JobFile.slug(name) }

    // MARK: Last valid copies

    private func cacheURL(_ id: String) -> URL { cacheDirectory.appendingPathComponent(id + ".yaml") }

    private func cached(_ id: String) -> JobDocument? {
        guard let text = try? String(contentsOf: cacheURL(id), encoding: .utf8) else { return nil }
        return try? JobFile.decodeDocument(text, id: id)
    }

    private func writeCache(_ id: String, text: String) {
        try? files.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? text.write(to: cacheURL(id), atomically: true, encoding: .utf8)
    }

    private func removeCache(_ id: String) {
        try? files.removeItem(at: cacheURL(id))
    }
}
