import AppKit
import Observation
import SchedulerCore
import SchedulerMCP

enum DetailTab: String, CaseIterable, Identifiable {
    case runs = "Runs"
    case output = "Output"
    case script = "Script"
    case configuration = "Configuration"

    var id: String { rawValue }
}

/// What the main pane shows: one job, or one group.
enum Shown: Hashable {
    case job(String)
    case group(String)
}

/// What the sidebar lists: the groups with their jobs, or every job by what it did last.
enum SidebarMode: String, CaseIterable, Identifiable {
    case groups = "Groups"
    case activity = "Activity"

    var id: String { rawValue }
}

/// A name being asked for.
struct NamePrompt: Equatable {
    enum Purpose: Equatable {
        /// A new group; `moving` is a job to put in it once it exists.
        case newGroup(moving: String?)
        case renameJob(String)
        case renameGroup(String)
    }

    let purpose: Purpose
    var text: String

    var title: String {
        switch purpose {
        case .newGroup: "New group"
        case .renameJob: "Rename job"
        case .renameGroup: "Rename group"
        }
    }

    var confirm: String {
        if case .newGroup = purpose { "Create" } else { "Rename" }
    }
}

/// Everything the windows share: the engine plus what is selected and shown.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let engine: Engine
    let settings: AppSettings
    /// The MCP server, through which agents see and change jobs when that is switched on.
    let mcp: MCPService
    /// The job or group in the main pane.
    var shown: Shown?
    var sidebar: SidebarMode = .groups
    var query = "" { didSet { filteredCollapsed.removeAll() } }
    var statusFilter: JobStatus? { didSet { filteredCollapsed.removeAll() } }
    private var filteredCollapsed = Set<String>()
    var filterExpanded = false
    var filterFocusRequest = 0
    var activeFilterCount: Int {
        (statusFilter == nil ? 0 : 1) + (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
    }
    var filtering: Bool { activeFilterCount > 0 }

    func showFilters() {
        filterExpanded = true
        filterFocusRequest += 1
    }

    func clearFilters() {
        filterExpanded = false
        query = ""
        statusFilter = nil
    }

    func matches(_ entry: JobEntry) -> Bool {
        if let statusFilter, engine.status(of: entry.id) != statusFilter { return false }
        return !filtering || entry.job.matches(query, group: entry.groupID.flatMap(engine.jobs.group))
    }

    func members(_ group: GroupEntry) -> [JobEntry] {
        engine.jobs.entries(in: group.id).filter { matches($0) }
    }

    var visibleGroups: [GroupEntry] {
        engine.jobs.groups.filter { group in
            !filtering || !members(group).isEmpty ||
                (group.jobIDs.isEmpty && (statusFilter == nil || (statusFilter == .fileError && group.error != nil))
                 && group.matches(query))
        }
    }
    var tab: DetailTab = .runs
    /// Keep the newest output in view while a run is live.
    var follow = true
    /// The job waiting for the "Delete?" question to be answered.
    var deleteCandidate: JobEntry?
    /// The group waiting for the same question.
    var deleteGroupCandidate: GroupEntry?
    /// The name being typed for a new group or a rename.
    var namePrompt: NamePrompt?
    var alertMessage: String?
    /// The editor settings panel on the Script tab.
    var showEditorSettings = false
    /// The pane the Settings window shows.
    var settingsTab: SettingsTab = .general
    /// Scripts opened in the editor, by file path. They stay open so unsaved edits survive switching jobs and tabs.
    private(set) var documents: [String: ScriptDocument] = [:]
    /// The run picked in each job's table. No entry means "the newest".
    private var pickedRun: [String: String] = [:]

    init(engine: Engine = Engine()) {
        self.engine = engine
        settings = AppSettings(defaults: Self.defaults)
        mcp = MCPService(
            engine: engine, access: MCPAccess(support: engine.locations.support),
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        )
        // Jobs also change from outside the window: on disk, or through an agent connected over MCP.
        engine.onMoved = { [weak self] old, new in self?.moved(old, to: new) }
        engine.onJobsChanged = { [weak self] in self?.repairSelection() }
    }

    /// Preferences live in the app's own defaults, except when a throwaway `SCHEDULER_HOME` is in use:
    /// then they go to a separate domain, so trying things out never changes the real preferences.
    static let sandboxDefaultsName = MCPAccess.sandboxPreferencesDomain

    /// The `scheduler-mcp` command reads the same preferences, so the rule for which ones lives with it.
    static var defaults: UserDefaults {
        let domain = MCPAccess.preferencesDomain
        return (domain == MCPAccess.appPreferencesDomain ? nil : UserDefaults(suiteName: domain)) ?? .standard
    }

    func start() {
        engine.start()
        applyMCPSettings()
        if shown == nil {
            shown = engine.jobs.entries.first.map { .job($0.id) } ?? engine.jobs.groups.first.map { .group($0.id) }
        }
    }

    // MARK: MCP

    /// Starts or stops listening for agents, as the settings say.
    func applyMCPSettings() {
        mcp.update(enabled: settings.mcpEnabled, port: settings.mcpPort)
    }

    /// The `scheduler-mcp` command inside this app, which MCP clients launch.
    var mcpCommandPath: String {
        (Bundle.main.url(forAuxiliaryExecutable: "scheduler-mcp") ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/scheduler-mcp")).path
    }

    // MARK: Selection

    /// The selected job's id, or nil when a group (or nothing) is shown.
    var selection: String? {
        get { if case .job(let id) = shown { id } else { nil } }
        set {
            shown = newValue.map(Shown.job)
            // A job picked from anywhere is visible in the sidebar's tree.
            if let group = newValue.flatMap(Job.groupID(of:)) { expand(group) }
        }
    }

    /// The selected group's id, or nil when a job (or nothing) is shown.
    var groupSelection: String? {
        get { if case .group(let id) = shown { id } else { nil } }
        set {
            shown = newValue.map(Shown.group)
            if let newValue { expand(newValue) }
        }
    }

    /// True while this model is deleting something itself, and will choose what to show next.
    private var deleting = false

    /// When what was shown is gone, shows the nearest thing that is still there: the job's group, or the first item.
    private func repairSelection() {
        guard !deleting, let shown else { return }
        switch shown {
        case .job(let id):
            guard engine.jobs.entry(id) == nil else { return }
            if let group = Job.groupID(of: id), engine.jobs.group(group) != nil {
                self.shown = .group(group)
                return
            }
        case .group(let id):
            guard engine.jobs.group(id) == nil else { return }
        }
        self.shown = engine.jobs.groups.first.map { .group($0.id) } ?? engine.jobs.entries.first.map { .job($0.id) }
    }

    var selectedEntry: JobEntry? { selection.flatMap { engine.jobs.entry($0) } }

    var selectedGroup: GroupEntry? { groupSelection.flatMap { engine.jobs.group($0) } }

    /// The group in play: the one shown, or the one the shown job is in.
    var contextGroup: GroupEntry? {
        selectedGroup ?? selectedEntry?.groupID.flatMap { engine.jobs.group($0) }
    }

    func isExpanded(_ groupID: String) -> Bool { !(filtering ? filteredCollapsed : settings.collapsedGroups).contains(groupID) }

    private func expand(_ groupID: String) {
        if filtering { filteredCollapsed.remove(groupID); return }
        if settings.collapsedGroups.contains(groupID) { settings.collapsedGroups.remove(groupID) }
    }

    func toggleExpanded(_ groupID: String) {
        if filtering { filteredCollapsed.formSymmetricDifference([groupID]); return }
        if settings.collapsedGroups.contains(groupID) {
            settings.collapsedGroups.remove(groupID)
        } else {
            settings.collapsedGroups.insert(groupID)
        }
    }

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

    /// Makes a new job, on its own or at the end of a group, and opens its settings.
    func newJob(in groupID: String? = nil) {
        do {
            let job = try engine.jobs.create(in: groupID)
            clearFilters()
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

    /// Puts back the last valid version of a broken file. `id` may be a job's or a group's.
    func restoreLastValid(_ id: String) {
        do {
            try engine.jobs.restoreLastValid(id)
        } catch {
            alertMessage = "The file could not be restored. \(error.localizedDescription)"
        }
    }

    func delete(_ entry: JobEntry) {
        let siblings = entry.groupID.map { engine.jobs.entries(in: $0).map(\.id) } ?? engine.jobs.looseEntries.map(\.id)
        deleting = true
        defer { deleting = false }
        do {
            try engine.delete(entry.id)
            forgetDocument(of: entry)
            pickedRun[entry.id] = nil
            guard selection == entry.id else { return }
            // Select a neighbour, so the window is never left on nothing.
            let index = siblings.firstIndex(of: entry.id) ?? 0
            let remaining = siblings.filter { $0 != entry.id }
            if !remaining.isEmpty {
                selection = remaining[min(index, remaining.count - 1)]
            } else if let groupID = entry.groupID {
                groupSelection = groupID
            } else {
                shown = engine.jobs.entries.first.map { .job($0.id) } ?? engine.jobs.groups.first.map { .group($0.id) }
            }
            tab = .runs
        } catch {
            alertMessage = "The job could not be deleted. \(error.localizedDescription)"
        }
    }

    private func forgetDocument(of entry: JobEntry) {
        if let path = entry.job.scriptURL?.path, !engine.jobs.jobs.contains(where: { $0.scriptURL?.path == path }) {
            documents.removeValue(forKey: path)?.stopWatching()
        }
    }

    // MARK: Groups

    func runGroup(_ id: String, mode: GroupRun.Mode = .inOrder) {
        for jobID in engine.jobs.group(id)?.jobIDs ?? [] { pickedRun[jobID] = nil }
        follow = true
        engine.runGroup(id, mode: mode)
    }

    func stopGroup(_ id: String) { engine.stopGroup(id) }

    func deleteGroup(_ group: GroupEntry) {
        let members = engine.jobs.entries(in: group.id)
        let wasShown = groupSelection == group.id || selectedEntry?.groupID == group.id
        deleting = true
        defer { deleting = false }
        do {
            try engine.deleteGroup(group.id)
            for entry in members {
                forgetDocument(of: entry)
                pickedRun[entry.id] = nil
            }
            settings.collapsedGroups.remove(group.id)
            if wasShown {
                shown = engine.jobs.groups.first.map { .group($0.id) } ?? engine.jobs.entries.first.map { .job($0.id) }
                tab = .runs
            }
        } catch {
            alertMessage = "The group could not be deleted. \(error.localizedDescription)"
        }
    }

    /// A job's id changed because it moved: what was picked for it follows.
    private func moved(_ old: String, to new: String) {
        guard old != new else { return }
        pickedRun[new] = pickedRun.removeValue(forKey: old)
        if selection == old { selection = new }
    }

    private static let busy = "Stop the job first: it cannot be moved while it is running."

    func move(_ jobID: String, toGroup groupID: String) {
        do {
            // The engine says where it went, and `moved` follows it.
            guard try engine.move(jobID, toGroup: groupID) != nil else {
                alertMessage = Self.busy
                return
            }
        } catch {
            alertMessage = "The job could not be moved. \(error.localizedDescription)"
        }
    }

    func removeFromGroup(_ jobID: String) {
        do {
            guard try engine.removeFromGroup(jobID) != nil else {
                alertMessage = Self.busy
                return
            }
        } catch {
            alertMessage = "The job could not be taken out of its group. \(error.localizedDescription)"
        }
    }

    /// Moves the job at `from` in a group's run order to `to`.
    func reorder(_ groupID: String, from: Int, to: Int) {
        do {
            try engine.jobs.reorder(groupID, from: from, to: to)
        } catch {
            alertMessage = "The order could not be changed. \(error.localizedDescription)"
        }
    }

    // MARK: Names

    func askForNewGroup(moving jobID: String? = nil) {
        namePrompt = NamePrompt(purpose: .newGroup(moving: jobID), text: "New group")
    }

    func askToRename(job entry: JobEntry) {
        namePrompt = NamePrompt(purpose: .renameJob(entry.id), text: entry.job.name)
    }

    func askToRename(group: GroupEntry) {
        namePrompt = NamePrompt(purpose: .renameGroup(group.id), text: group.name)
    }

    /// Acts on the name that was typed. An empty name leaves the question open.
    func commitNamePrompt() {
        guard let prompt = namePrompt else { return }
        let name = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        namePrompt = nil
        do {
            switch prompt.purpose {
            case .newGroup(let moving):
                let group = try engine.jobs.createGroup(name: name)
                clearFilters()
                if let moving {
                    move(moving, toGroup: group.id)
                } else {
                    groupSelection = group.id
                }
            case .renameJob(let id):
                guard var job = engine.jobs.entry(id)?.job, job.name != name else { return }
                job.name = name
                try engine.jobs.update(job)
            case .renameGroup(let id):
                guard engine.jobs.group(id)?.name != name else { return }
                try engine.jobs.renameGroup(id, to: name)
            }
        } catch {
            alertMessage = "The name could not be saved. \(error.localizedDescription)"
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

    func openScriptInEditor(_ entry: JobEntry) {
        guard let url = entry.job.scriptURL, FileManager.default.fileExists(atPath: url.path) else {
            alertMessage = entry.job.run.isEmpty ? "No script has been chosen for this job." : "The script \(entry.job.run) was not found."
            return
        }
        openInEditor(url)
    }

    /// Shows the file that holds a job or a group in Finder.
    func revealFile(_ id: String) {
        NSWorkspace.shared.activateFileViewerSelecting([engine.jobs.fileURL(for: id)])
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
