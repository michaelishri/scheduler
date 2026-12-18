import Foundation
import Observation

public enum RunTrigger: String, Codable, Sendable {
    /// By its own schedule, by hand, as part of its group being run, or by an agent connected over MCP.
    case schedule, manual, group, agent
}

public enum RunStatus: String, Codable, Sendable {
    case running, succeeded, failed, stopped
}

/// One run of a job.
public struct RunRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var jobID: String
    public var start: Date
    public var end: Date?
    public var trigger: RunTrigger
    public var status: RunStatus
    public var exitCode: Int32?
    public var signal: Int32?
    /// True when the output was cut off at the size limit.
    public var truncated: Bool

    public var duration: TimeInterval? { end.map { $0.timeIntervalSince(start) } }
}

/// Decodes UTF-8 that arrives in arbitrary chunks without breaking a character in two.
struct UTF8Chunker {
    private var pending = Data()

    mutating func decode(_ data: Data) -> String {
        pending.append(data)
        let bytes = [UInt8](pending)
        var cut = bytes.count
        // Walk back over at most one unfinished character at the end.
        var index = bytes.count - 1
        var trailing = 0
        while index >= 0, trailing < 4 {
            let byte = bytes[index]
            if byte & 0xC0 == 0x80 {
                trailing += 1
                index -= 1
                continue
            }
            let needed = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            if needed > trailing + 1 { cut = index }
            break
        }
        pending = Data(bytes[cut...])
        return String(decoding: bytes[..<cut], as: UTF8.self)
    }

    mutating func flush() -> String {
        defer { pending = Data() }
        return String(decoding: pending, as: UTF8.self)
    }
}

/// Run history and output. Each run is a small JSON file plus a log file under `root/<job id>/`.
/// A job in a group has an id of two parts, so its folder is `root/<group id>/<job id>/`.
@MainActor
@Observable
public final class RunStore {
    /// Runs by job id, newest first.
    public private(set) var runs: [String: [RunRecord]] = [:]
    /// The output so far of runs that are still going, by run id.
    public private(set) var liveOutput: [String: String] = [:]

    public let root: URL
    @ObservationIgnored public var keepPerJob = 50
    @ObservationIgnored public var outputLimit = 5 * 1024 * 1024

    private struct OpenRun {
        var jobID: String
        var handle: FileHandle?
        var written = 0
        var chunker = UTF8Chunker()
        var truncated = false
    }

    @ObservationIgnored private var open: [String: OpenRun] = [:]
    @ObservationIgnored private var lastRead: (jobID: String, id: String, text: String)?
    @ObservationIgnored private let files = FileManager.default

    public init(root: URL) {
        self.root = root
    }

    public func latest(_ jobID: String) -> RunRecord? { runs[jobID]?.first }

    public func run(_ id: String, job jobID: String) -> RunRecord? { runs[jobID]?.first { $0.id == id } }

    // MARK: Loading

    public func load() {
        var loaded: [String: [RunRecord]] = [:]
        func read(_ folder: URL, jobID: String) {
            var records: [RunRecord] = []
            for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url), var record = try? Self.decoder.decode(RunRecord.self, from: data) else { continue }
                if record.status == .running {
                    // The app went away while this was running.
                    record.status = .failed
                    save(record)
                }
                records.append(record)
            }
            if !records.isEmpty {
                loaded[jobID] = records.sorted { ($0.start, $0.id) > ($1.start, $1.id) }
            }
        }
        func folders(in folder: URL) -> [URL] {
            ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter(\.hasDirectoryPath)
        }
        for folder in folders(in: root) {
            // A job on its own keeps its runs here; a group keeps one folder per job inside.
            read(folder, jobID: folder.lastPathComponent)
            for inner in folders(in: folder) {
                read(inner, jobID: Job.id(group: folder.lastPathComponent, local: inner.lastPathComponent))
            }
        }
        runs = loaded
    }

    // MARK: Recording a run

    public func begin(jobID: String, trigger: RunTrigger, at start: Date) -> RunRecord {
        let folder = self.folder(jobID)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        // Live output and open files are looked up by run id alone, so an id must be unique across every job:
        // two jobs due at the same minute start in the same instant.
        var id = Self.stamp(start)
        var counter = 2
        while open[id] != nil || runs.values.contains(where: { $0.contains { $0.id == id } }) || files.fileExists(atPath: metaURL(jobID, id).path) {
            id = "\(Self.stamp(start))-\(counter)"
            counter += 1
        }
        let record = RunRecord(id: id, jobID: jobID, start: start, end: nil, trigger: trigger, status: .running, exitCode: nil, signal: nil, truncated: false)
        files.createFile(atPath: logURL(jobID, id).path, contents: nil)
        open[id] = OpenRun(jobID: jobID, handle: try? FileHandle(forWritingTo: logURL(jobID, id)))
        liveOutput[id] = ""
        runs[jobID, default: []].insert(record, at: 0)
        save(record)
        return record
    }

    public func append(_ runID: String, data: Data) {
        guard var run = open[runID], !run.truncated else { return }
        var data = data
        let room = outputLimit - run.written
        if data.count > room {
            data = data.prefix(max(0, room))
            run.truncated = true
        }
        run.written += data.count
        try? run.handle?.write(contentsOf: data)
        var text = run.chunker.decode(data)
        if run.truncated {
            let notice = "\n[Output cut off at \(Self.sizeText(outputLimit))]\n"
            text += run.chunker.flush() + notice
            try? run.handle?.write(contentsOf: Data(notice.utf8))
        }
        open[runID] = run
        if !text.isEmpty { liveOutput[runID, default: ""] += text }
    }

    public func append(_ runID: String, text: String) {
        append(runID, data: Data(text.utf8))
    }

    public func finish(_ runID: String, status: RunStatus, exitCode: Int32?, signal: Int32?, at end: Date) {
        guard var run = open.removeValue(forKey: runID) else { return }
        let rest = run.chunker.flush()
        if !rest.isEmpty { liveOutput[runID, default: ""] += rest }
        try? run.handle?.close()
        lastRead = (run.jobID, runID, liveOutput[runID] ?? "")
        liveOutput[runID] = nil

        guard var list = runs[run.jobID], let index = list.firstIndex(where: { $0.id == runID }) else { return }
        list[index].end = end
        list[index].status = status
        list[index].exitCode = exitCode
        list[index].signal = signal
        list[index].truncated = run.truncated
        save(list[index])
        // Keep only the newest runs.
        for old in list.dropFirst(keepPerJob) where old.status != .running {
            try? files.removeItem(at: metaURL(old.jobID, old.id))
            try? files.removeItem(at: logURL(old.jobID, old.id))
        }
        runs[run.jobID] = Array(list.prefix(keepPerJob))
    }

    // MARK: Reading

    /// The output of a run: live while it is going, from its log file afterwards.
    public func output(of run: RunRecord) -> String {
        if let live = liveOutput[run.id] { return live }
        if let lastRead, lastRead.id == run.id, lastRead.jobID == run.jobID { return lastRead.text }
        let text = (try? Data(contentsOf: logURL(run.jobID, run.id))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        lastRead = (run.jobID, run.id, text)
        return text
    }

    /// Removes a job's history. A run of it that is still going is forgotten too: nothing more is recorded for it.
    public func removeAll(jobID: String) {
        for (runID, run) in open where run.jobID == jobID {
            try? run.handle?.close()
            open[runID] = nil
            liveOutput[runID] = nil
        }
        if lastRead?.jobID == jobID { lastRead = nil }
        try? files.removeItem(at: folder(jobID))
        runs[jobID] = nil
    }

    /// Removes the history of every job in a group, and the group's folder.
    public func removeAll(group groupID: String) {
        let prefix = groupID + "/"
        for jobID in Set(runs.keys).union(open.values.map(\.jobID)) where jobID.hasPrefix(prefix) {
            removeAll(jobID: jobID)
        }
        try? files.removeItem(at: folder(groupID))
    }

    /// Carries a job's history over to a new id, for a job that moved into or out of a group.
    /// A job that is running keeps its history where it is.
    public func move(jobID old: String, to new: String) {
        guard old != new, !open.values.contains(where: { $0.jobID == old }) else { return }
        let source = folder(old), target = folder(new)
        if lastRead?.jobID == old || lastRead?.jobID == new { lastRead = nil }
        // Anything already at the new place was left behind by a job that no longer exists.
        try? files.removeItem(at: target)
        runs[new] = nil
        guard files.fileExists(atPath: source.path) else {
            runs[old] = nil
            return
        }
        try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? files.moveItem(at: source, to: target)) != nil else { return }
        var list = runs.removeValue(forKey: old) ?? []
        for index in list.indices {
            list[index].jobID = new
            save(list[index])
        }
        if !list.isEmpty { runs[new] = list }
    }

    // MARK: Files

    private func folder(_ jobID: String) -> URL { root.appendingPathComponent(jobID, isDirectory: true) }
    private func metaURL(_ jobID: String, _ id: String) -> URL { folder(jobID).appendingPathComponent(id + ".json") }
    public func logURL(_ jobID: String, _ id: String) -> URL { folder(jobID).appendingPathComponent(id + ".log") }

    /// Where runs are kept under a support folder.
    public static func root(support: URL) -> URL { support.appendingPathComponent("runs") }

    /// A run's log, for a copy of Scheduler that reads the output while another copy runs the job.
    public static func logURL(support: URL, job jobID: String, run id: String) -> URL {
        root(support: support).appendingPathComponent(jobID, isDirectory: true).appendingPathComponent(id + ".log")
    }

    private func save(_ record: RunRecord) {
        guard let data = try? Self.encoder.encode(record) else { return }
        try? files.createDirectory(at: folder(record.jobID), withIntermediateDirectories: true)
        try? data.write(to: metaURL(record.jobID, record.id), options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()

    /// "20261217-143000-123" in UTC: sorts by time and is safe in a file name.
    private static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d-%03d",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0,
            (parts.nanosecond ?? 0) / 1_000_000
        )
    }

    private static func sizeText(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 ? "\(bytes / (1024 * 1024)) MB" : bytes >= 1024 ? "\(bytes / 1024) KB" : "\(bytes) bytes"
    }
}
