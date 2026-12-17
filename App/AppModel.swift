import AppKit
import Observation
import SchedulerCore

enum DetailTab: String, CaseIterable, Identifiable {
    case runs = "Runs"
    case output = "Output"
    case script = "Script"
    case configuration = "Configuration"

    var id: String { rawValue }
}

/// Everything the windows share: the engine plus what is selected and shown.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let engine: Engine
    let settings: AppSettings
    var selection: String?
    var tab: DetailTab = .runs
    /// Keep the newest output in view while a run is live.
    var follow = true
    /// The job waiting for the "Delete?" question to be answered.
    var deleteCandidate: JobEntry?
    var alertMessage: String?
    /// The editor settings panel on the Script tab.
    var showEditorSettings = false
    /// Scripts opened in the editor, by file path. They stay open so unsaved edits survive switching jobs and tabs.
    private(set) var documents: [String: ScriptDocument] = [:]
    /// The run picked in each job's table. No entry means "the newest".
    private var pickedRun: [String: String] = [:]

    init(engine: Engine = Engine()) {
        self.engine = engine
        settings = AppSettings(defaults: Self.defaults)
    }

    /// Preferences live in the app's own defaults, except when a throwaway `SCHEDULER_HOME` is in use:
    /// then they go to a separate domain, so trying things out never changes the real preferences.
    static let sandboxDefaultsName = "cc.mishri.scheduler.sandbox"

    static var defaults: UserDefaults {
        let sandboxed = !(ProcessInfo.processInfo.environment["SCHEDULER_HOME"] ?? "").isEmpty
        return (sandboxed ? UserDefaults(suiteName: sandboxDefaultsName) : nil) ?? .standard
    }

    func start() {
        engine.start()
        if selection == nil { selection = engine.jobs.entries.first?.id }
    }

    var selectedEntry: JobEntry? { selection.flatMap { engine.jobs.entry($0) } }

    // MARK: Runs

    func runs(of jobID: String) -> [RunRecord] { engine.runs.runs[jobID] ?? [] }

    /// The run whose output is on screen: the picked one, or the newest.
    func shownRun(of jobID: String) -> RunRecord? {
        let all = runs(of: jobID)
        if let picked = pickedRun[jobID], let run = all.first(where: { $0.id == picked }) { return run }
        return all.first
    }

    func pick(run runID: String?, of jobID: String) {
        // Picking the newest run means "stay on the newest", so the next run takes over the view.
        pickedRun[jobID] = runID == runs(of: jobID).first?.id ? nil : runID
    }

    /// Moves to the run before (older) or after (newer) the one shown.
    func step(_ jobID: String, older: Bool) {
        let all = runs(of: jobID)
        guard let shown = shownRun(of: jobID), let index = all.firstIndex(of: shown) else { return }
        let next = index + (older ? 1 : -1)
        guard all.indices.contains(next) else { return }
        pick(run: all[next].id, of: jobID)
    }

    func canStep(_ jobID: String, older: Bool) -> Bool {
        let all = runs(of: jobID)
        guard let shown = shownRun(of: jobID), let index = all.firstIndex(of: shown) else { return false }
        return all.indices.contains(index + (older ? 1 : -1))
    }

    func isLive(_ run: RunRecord?) -> Bool { run?.status == .running }

    func runNow(_ jobID: String) {
        pickedRun[jobID] = nil
        follow = true
        engine.runNow(jobID)
    }

    func stop(_ jobID: String) { engine.stop(jobID) }

    // MARK: Jobs

    func newJob() {
        do {
            let job = try engine.jobs.create()
            selection = job.id
            tab = .configuration
        } catch {
            alertMessage = "The job could not be created. \(error.localizedDescription)"
        }
    }

    func update(_ job: Job) {
        do {
            try engine.jobs.update(job)
        } catch {
            alertMessage = "The job file could not be saved. \(error.localizedDescription)"
        }
    }

    func setEnabled(_ jobID: String, _ enabled: Bool) {
        guard var job = engine.jobs.entry(jobID)?.job else { return }
        job.enabled = enabled
        update(job)
    }

    func restoreLastValid(_ jobID: String) {
        do {
            try engine.jobs.restoreLastValid(jobID)
        } catch {
            alertMessage = "The job file could not be restored. \(error.localizedDescription)"
        }
    }

    func delete(_ entry: JobEntry) {
        let ids = engine.jobs.entries.map(\.id)
        do {
            try engine.delete(entry.id)
            if let path = entry.job.scriptURL?.path, !engine.jobs.jobs.contains(where: { $0.scriptURL?.path == path }) {
                documents.removeValue(forKey: path)?.stopWatching()
            }
            pickedRun[entry.id] = nil
            if selection == entry.id {
                // Select the neighbour, so the window is never left on nothing.
                let index = ids.firstIndex(of: entry.id) ?? 0
                let remaining = engine.jobs.entries.map(\.id)
                selection = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
                tab = .runs
            }
        } catch {
            alertMessage = "The job could not be deleted. \(error.localizedDescription)"
        }
    }

    // MARK: Scripts

    func document(for entry: JobEntry) -> ScriptDocument? {
        entry.job.scriptURL.flatMap { documents[$0.path] }
    }

    func openDocument(for entry: JobEntry) {
        guard let url = entry.job.scriptURL, documents[url.path] == nil else { return }
        let document = ScriptDocument(url: url)
        document.startWatching()
        documents[url.path] = document
    }

    var currentDocument: ScriptDocument? { selectedEntry.flatMap { document(for: $0) } }

    var unsavedDocuments: [ScriptDocument] { documents.values.filter(\.isDirty) }

    func save(_ document: ScriptDocument) {
        do {
            try document.save()
        } catch {
            alertMessage = "The script could not be saved. \(error.localizedDescription)"
        }
    }

    /// Looks at every open script and the jobs folder again, in case a change notice was missed.
    func refreshFromDisk() {
        engine.jobs.reload()
        for document in documents.values { document.diskChanged() }
    }

    // MARK: Files

    func revealScript(_ entry: JobEntry) {
        guard let url = entry.job.scriptURL, FileManager.default.fileExists(atPath: url.path) else {
            alertMessage = entry.job.run.isEmpty ? "No script has been chosen for this job." : "The script \(entry.job.run) was not found."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealJobFile(_ entry: JobEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([engine.jobs.fileURL(for: entry.id)])
    }

    /// The app that opens scripts and job files for editing outside Scheduler. Nil means the system's choice.
    var externalEditor: URL? { settings.externalEditorURL }

    var externalEditorLabel: String {
        externalEditor.map { "Open in \(ExternalEditor.name(of: $0))" } ?? "Open in editor"
    }

    func openInEditor(_ url: URL) {
        if !ExternalEditor.open(url, preferred: externalEditor) {
            alertMessage = "No app could be found to open \(url.lastPathComponent)."
        }
    }
}
