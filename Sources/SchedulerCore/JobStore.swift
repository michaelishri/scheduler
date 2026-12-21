import Foundation
import Observation

/// One job as the app sees it.
public struct JobEntry: Identifiable, Equatable, Sendable {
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
public struct GroupEntry: Identifiable, Equatable, Sendable {
    /// The group file's name without ".yaml".
    public let id: String
    public var name: String
    public var description: String = ""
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
                    id: group.id, name: group.name, description: group.description, jobIDs: group.jobs.map(\.id), fileName: fileName,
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

    public func problem(source: String, target: String) -> String? {
        guard entry(source)?.hasValidSettings == true else { return "Missing source job: \(source)" }
        var pending = [source]
        var visited = Set<String>()
        while let id = pending.popLast() {
            if id == target { return "Circular trigger through \(source)" }
            if visited.insert(id).inserted, let job = entry(id)?.job {
                pending += job.startTriggers.compactMap(\.source)
            }
        }
        return nil
    }

    public func label(_ trigger: StartTrigger) -> String {
        if let id = trigger.source {
            guard let source = entry(id) else { return "After \(id) succeeds" }
            let name = source.job.name
            let repeated = entries.contains { $0.id != id && $0.job.name == name }
            return repeated ? "After \(name) (\(id)) succeeds" : "After \(name) succeeds"
        }
        return ScheduleText.summary(trigger.clockSchedule ?? .manual)
    }

    public func details(_ job: Job) -> String {
        job.startTriggers.map { trigger in
            if let id = trigger.source, let issue = problem(source: id, target: job.id) { return issue }
            return label(trigger)
        }.joined(separator: "\n")
    }

    public func summary(_ job: Job) -> String {
        job.startTriggers.count == 1 ? details(job) : ScheduleText.summary(job.schedule)
    }

    private func validate(_ job: Job) throws {
        let list = job.startTriggers.map(\.normalized)
        guard Set(list).count == list.count else { throw JobStoreError("Duplicate start trigger.") }
        for trigger in list where entry(job.id)?.job.startTriggers.contains(trigger) != true {
            if let id = trigger.source, let issue = problem(source: id, target: job.id) {
                throw JobStoreError(issue)
            }
        }
    }

    /// Writes a job's settings to its file: its own, or its group's.
    public func update(_ job: Job) throws {
        try validate(job)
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
    public func create(name: String = "New job", in groupID: String? = nil, configure: (inout Job) -> Void = { _ in }) throws -> Job {
        guard let groupID else {
            var job = Job(id: nextJobID(), name: name, run: "", schedule: .every(minutes: 60), enabled: true)
            configure(&job)
            try validate(job)
            try save(.job(job), id: job.id)
            return job
        }
        var group = try requireGroup(groupID)
        let local = nextJobID()
        var job = Job(id: Job.id(group: groupID, local: local), name: name, run: "", schedule: .manual, enabled: true)
        configure(&job)
        try validate(job)
        group.jobs.append(job)
        try save(.group(group), id: groupID)
        return job
    }

    /// Creates a new, empty group in its own file.
    @discardableResult
    public func createGroup(name: String = "New group", description: String = "") throws -> JobGroup {
        let group = JobGroup(id: freeFileID(JobFile.slug(name, fallback: "group")), name: name, description: description)
        try save(.group(group), id: group.id)
        return group
    }

    public func renameGroup(_ id: String, to name: String) throws {
        try updateGroup(id, name: name)
    }

    public func updateGroup(_ id: String, name: String? = nil, description: String? = nil) throws {
        var group = try requireGroup(id)
        if let name { group.name = name }
        if let description { group.description = description }
        try save(.group(group), id: id)
    }

    public func dependents(of ids: Set<String>) -> [Job] {
        jobs.filter { !ids.contains($0.id) && !ids.isDisjoint(with: $0.startTriggers.compactMap(\.source)) }
    }

    public func delete(_ id: String) throws {
        try change([id], removing: id)
    }

    public func deleteGroup(_ id: String) throws {
        try change(Set(group(id)?.jobIDs ?? []), removing: id)
    }

    @discardableResult
    public func move(_ id: String, toGroup groupID: String) throws -> String {
        guard let entry = entry(id), entry.hasValidSettings else { throw JobStoreError("Fix the job file first.") }
        guard entry.groupID != groupID else { return id }
        let target = try requireGroup(groupID)
        var taken = Set(target.jobs.map { Job.localID(of: $0.id) })
        var job = entry.job
        job.id = Job.id(group: groupID, local: JobFile.free(Job.localID(of: id), taken: &taken))
        try change([id], removing: id, moved: job)
        return job.id
    }

    @discardableResult
    public func removeFromGroup(_ id: String) throws -> String {
        guard let entry = entry(id), entry.groupID != nil else { return id }
        guard entry.hasValidSettings else { throw JobStoreError("Fix the group file first.") }
        var job = entry.job
        job.id = freeFileID(Job.localID(of: id))
        try change([id], removing: id, moved: job)
        return job.id
    }

    /// Combine edits by file, including links inside either group involved in a move.
    private func change(_ ids: Set<String>, removing id: String, moved: Job? = nil) throws {
        var edits: [String: JobDocument] = [:]
        if let groupID = Job.groupID(of: id) {
            var group = try requireGroup(groupID)
            group.jobs.removeAll { $0.id == id }
            edits[groupID] = .group(group)
        }
        if let moved {
            if let groupID = moved.groupID {
                var group = try requireGroup(groupID)
                group.jobs.append(moved)
                edits[groupID] = .group(group)
            } else { edits[moved.id] = .job(moved) }
        }
        for var job in dependents(of: ids) {
            job.startTriggers = job.startTriggers.compactMap { trigger in
                guard let source = trigger.source, ids.contains(source) else { return trigger }
                return moved.map { .afterSuccess(jobID: $0.id) }
            }
            if job.isManual { job.enabled = true }
            if let groupID = job.groupID {
                var group = try requireGroup(groupID)
                if case .group(let updated)? = edits[groupID] { group = updated }
                if let index = group.jobs.firstIndex(where: { $0.id == job.id }) { group.jobs[index] = job }
                edits[groupID] = .group(group)
            } else { edits[job.id] = .job(job) }
        }
        // A previously missing ID may already be referenced. Do not merge two
        // distinct links or introduce a cycle by assigning it during a move.
        if let moved, jobs.contains(where: { $0.startTriggers.contains(.afterSuccess(jobID: moved.id)) }) {
            throw JobStoreError("The destination ID is referenced by an unresolved trigger. Repair that link first.")
        }
        for key in edits.keys {
            if let state = states[key], state.error != nil || (try? String(contentsOf: state.url, encoding: .utf8)) != state.text {
                throw JobStoreError("Fix or reload \(key) before changing its triggers.")
            }
        }
        var next = states
        var written: [String] = []
        do {
            for (key, document) in edits {
                let text = JobFile.encode(document), url = fileURL(for: key)
                try text.write(to: url, atomically: true, encoding: .utf8)
                written.append(key)
                next[key] = FileState(id: key, url: url, text: text, document: document, error: nil, hasValid: true)
            }
            if Job.groupID(of: id) == nil {
                let url = fileURL(for: id)
                if files.fileExists(atPath: url.path) {
                    if moved == nil { try trash(url) } else { try files.removeItem(at: url) }
                }
                next[id] = nil
                removeCache(id)
            }
        } catch {
            var failures: [String] = []
            for key in written.reversed() {
                do {
                    if let old = states[key] { try old.text.write(to: old.url, atomically: true, encoding: .utf8) }
                    else { try files.removeItem(at: fileURL(for: key)) }
                } catch { failures.append(key) }
            }
            reload()
            if !failures.isEmpty {
                throw JobStoreError("\(error.localizedDescription) Could not restore \(failures.joined(separator: ", ")).")
            }
            throw error
        }
        for key in written { if let state = next[key] { writeCache(key, text: state.text) } }
        apply(next)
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

private func containsQuery(_ query: String, in fields: [String]) -> Bool {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return term.isEmpty || fields.contains {
        $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

extension GroupEntry {
    public func matches(_ query: String) -> Bool {
        containsQuery(query, in: [name, description])
    }
}

extension Job {
    public func matches(_ query: String, group: GroupEntry?) -> Bool {
        containsQuery(query, in: [name, description, run]) || group?.matches(query) == true
    }
}
