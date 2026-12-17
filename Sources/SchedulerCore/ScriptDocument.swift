import Foundation
import Observation

/// A script file open in the editor: the text on screen, the text on disk, and what to do when they part ways.
///
/// Rules when the file changes on disk:
/// - no unsaved edits: the new version is loaded quietly;
/// - unsaved edits: they are kept, and `conflict` is `.changedOnDisk` until the user picks one version;
/// - the file is gone: `conflict` is `.missing`, and saving puts it back.
@MainActor
@Observable
public final class ScriptDocument {
    public enum Conflict: Equatable, Sendable {
        /// Another app saved a different version while there were unsaved edits here.
        case changedOnDisk
        /// The file was moved or deleted.
        case missing
    }

    public static let sizeLimit = 2 * 1024 * 1024

    public let url: URL
    /// What the editor shows.
    public var text = ""
    /// The file's text as this document last read or wrote it.
    public private(set) var savedText = ""
    public private(set) var conflict: Conflict?
    /// False until a file exists at `url`.
    public private(set) var exists = false
    /// Set when the file cannot be edited here (not text, or too large).
    public private(set) var unreadable: String?

    @ObservationIgnored private var diskText: String?
    @ObservationIgnored private var watcher: DirectoryWatcher?

    public var isDirty: Bool { text != savedText }
    public var isEditable: Bool { unreadable == nil }
    /// Saving waits until a changed-on-disk conflict is settled. A missing file can always be saved back.
    public var canSave: Bool { isEditable && conflict != .changedOnDisk && (isDirty || !exists) }
    public var canRevert: Bool { isEditable && conflict != .changedOnDisk && isDirty }

    public init(url: URL) {
        self.url = url
        load()
    }

    private enum Disk {
        case missing
        case unreadable(String)
        case text(String)
    }

    private func readDisk() -> Disk {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return .missing }
        if isFolder.boolValue { return .unreadable("This path is a folder, not a script.") }
        guard let data = try? Data(contentsOf: url) else { return .unreadable("The file could not be read.") }
        if data.count > Self.sizeLimit { return .unreadable("The file is too large to edit here.") }
        guard let text = String(data: data, encoding: .utf8) else { return .unreadable("The file is not plain text.") }
        return .text(text)
    }

    /// First read. A path with no file yet starts as an empty, saveable document.
    private func load() {
        switch readDisk() {
        case .missing:
            exists = false
        case .unreadable(let why):
            exists = true
            unreadable = why
        case .text(let disk):
            exists = true
            text = disk
            savedText = disk
        }
    }

    /// Call when the file may have changed: from the folder watcher, and when the app comes forward.
    public func diskChanged() {
        switch readDisk() {
        case .missing:
            // A file that never existed is simply new, not missing.
            if exists { conflict = .missing }
            exists = false
            diskText = nil
        case .unreadable(let why):
            exists = true
            unreadable = why
            conflict = nil
            diskText = nil
        case .text(let disk):
            exists = true
            unreadable = nil
            if disk == savedText {
                // Nothing new, or the other app put the old version back.
                conflict = nil
                diskText = nil
            } else if !isDirty || disk == text {
                if !isDirty { text = disk }
                savedText = disk
                conflict = nil
                diskText = nil
            } else {
                diskText = disk
                conflict = .changedOnDisk
            }
        }
    }

    /// Settles a changed-on-disk conflict in favour of the edits here. They stay unsaved; the next Save overwrites the file.
    public func keepMine() {
        guard conflict == .changedOnDisk, let diskText else { return }
        savedText = diskText
        self.diskText = nil
        conflict = nil
    }

    /// Settles a changed-on-disk conflict in favour of the file. The edits here are dropped.
    public func useDiskVersion() {
        guard conflict == .changedOnDisk, let diskText else { return }
        text = diskText
        savedText = diskText
        self.diskText = nil
        conflict = nil
    }

    public func revert() {
        guard canRevert else { return }
        text = savedText
    }

    public func save() throws {
        guard canSave else { return }
        try Self.write(text, to: url)
        savedText = text
        exists = true
        conflict = nil
        diskText = nil
    }

    /// Writes atomically, keeping the file's permissions. A new file is made executable.
    public static func write(_ text: String, to url: URL) throws {
        let files = FileManager.default
        // Write through a symlink rather than replacing it.
        let target = files.fileExists(atPath: url.path) ? url.resolvingSymlinksInPath() : url
        let folder = target.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = (try? files.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
        let temporary = folder.appendingPathComponent(".\(target.lastPathComponent).scheduler-\(UUID().uuidString)")
        do {
            try Data(text.utf8).write(to: temporary)
            try files.setAttributes([.posixPermissions: existing ?? NSNumber(value: 0o755)], ofItemAtPath: temporary.path)
            if rename(temporary.path, target.path) != 0 {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
            }
        } catch {
            try? files.removeItem(at: temporary)
            throw error
        }
    }

    // MARK: Watching

    public func startWatching() {
        guard watcher == nil else { return }
        let folder = url.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let watcher = DirectoryWatcher(paths: [folder.path]) { [weak self] in
            Task { @MainActor in self?.diskChanged() }
        }
        watcher.start()
        self.watcher = watcher
    }

    public func stopWatching() {
        watcher?.stop()
        watcher = nil
    }
}
