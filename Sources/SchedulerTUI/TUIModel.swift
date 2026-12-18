import Foundation
import Observation
import SchedulerControl
import SchedulerCore
import SchedulerMCP

public enum DetailTab: String, CaseIterable, Sendable {
    case runs = "Runs"
    case output = "Output"
    case script = "Script"
    case configuration = "Configuration"
}

/// A name being asked for.
public struct NamePrompt: Equatable, Sendable {
    public enum Purpose: Equatable, Sendable {
        /// A new group; `moving` is a job to put in it once it exists.
        case newGroup(moving: String?)
        case renameJob(String)
        case renameGroup(String)
    }

    public let purpose: Purpose
    public var text: String

    public var title: String {
        switch purpose {
        case .newGroup: "New group"
        case .renameJob: "Rename job"
        case .renameGroup: "Rename group"
        }
    }

    public var confirm: String {
        if case .newGroup = purpose { "Create" } else { "Rename" }
    }
}

/// Everything the terminal version's screens share: the session, what is selected, and what is
/// being asked. The counterpart of the app's `AppModel`, with the same rules and the same words;
/// what differs is that the jobs may be run by another copy, so every action is a request.
@MainActor
@Observable
public final class TUIModel {
    public let keeper: SessionKeeper
    public let settings: AppSettings
    /// Where the job files and the run logs are, whoever runs the jobs.
    public let locations: Engine.Locations

    public var shown: Shown?
    public var tab = DetailTab.runs
    public var sidebar = SidebarMode.groups
    /// Whether the output view keeps to the end of a run that is still going.
    public var follow = true

    /// A job whose deletion is waiting to be confirmed, and the same for a group.
    public var deleteCandidate: JobEntry?
    public var deleteGroupCandidate: GroupEntry?
    public var namePrompt: NamePrompt?
    public var alertMessage: String?

    public private(set) var documents: [String: ScriptDocument] = [:]
    /// The run picked in each job's table. No entry means "the newest".
    private var pickedRun: [String: String] = [:]
    /// Changes to jobs that have been asked for and not answered yet, by job id.
    @ObservationIgnored private var requested: [String: Job] = [:]
    /// Requests sent and not answered yet.
    public private(set) var pending = 0
    /// True while this model is deleting something itself, and will choose what to show next.
    private var deleting = false

    /// The MCP server, while this copy is the one that runs the jobs: agents reach whoever that is.
    public private(set) var mcp: MCPService?
    @ObservationIgnored private let version: String

    public init(keeper: SessionKeeper, settings: AppSettings, locations: Engine.Locations, version: String = "dev") {
        self.keeper = keeper
        self.settings = settings
        self.locations = locations
        self.version = version
        keeper.onSession = { [weak self] session in self?.adopt(session) }
    }

    public var session: (any SchedulerSession)? { keeper.session }

    /// Called with each new session: after a start, a hand-over, or the owner going away.
    private func adopt(_ session: any SchedulerSession) {
        session.onMoved = { [weak self] old, new in self?.moved(old, to: new) }
        session.onJobsChanged = { [weak self] in self?.repairSelection() }
        session.onSettingsChanged = { [weak self] in
            self?.settings.reload()
            self?.applyMCPSettings()
            self?.onSettingsReloaded?()
        }
        serve(session)
        repairSelection()
    }

    // MARK: MCP

    /// The copy that runs the jobs also answers agents, as the app does. A session that only follows
    /// another copy serves nothing: that copy does.
    private func serve(_ session: any SchedulerSession) {
        guard let local = session as? LocalSession else {
            mcp = nil
            return
        }
        let service = MCPService(engine: local.engine, access: MCPAccess(support: locations.support), version: version)
        local.services.mcpStatus = {
            let state: MCPStatus.State = switch service.state {
            case .off: .off
            case .starting: .starting
            case .listening(let port): .listening(port: port)
            case .failed(let why): .failed(why)
            }
            return MCPStatus(state: state, helperConnections: service.helperConnections)
        }
        local.services.newMCPToken = { service.newToken() }
        local.services.shutdown = { service.shutdownNow() }
        mcp = service
        applyMCPSettings()
    }

    /// Starts or stops listening for agents, as the settings say. Only the copy that runs the jobs listens.
    private func applyMCPSettings() {
        mcp?.update(enabled: settings.mcpEnabled, port: settings.mcpPort)
    }

    /// How the MCP server of the copy that runs the jobs is doing.
    public var mcpStatus: MCPStatus { session?.state.mcp ?? MCPStatus() }

    /// The token HTTP clients send. Empty until MCP has been switched on once.
    public var mcpToken: String {
        if let mcp { return mcp.token }
        let stored = try? String(contentsOf: MCPAccess(support: locations.support).tokenURL, encoding: .utf8)
        return stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func setMCPEnabled(_ enabled: Bool) {
        guard settings.mcpEnabled != enabled else { return }
        settings.mcpEnabled = enabled
        applyMCPSettings()
        shareSettings()
    }

    public func setMCPPort(_ port: Int) {
        guard settings.mcpPort != port else { return }
        settings.mcpPort = port
        applyMCPSettings()
        shareSettings()
    }

    public func newMCPToken() {
        act("A new token could not be made.") { try await $0.newMCPToken() }
    }

    /// The preferences were read again because another copy changed them.
    @ObservationIgnored public var onSettingsReloaded: (@MainActor () -> Void)?

    /// One line on who runs the jobs, for the screen's edge.
    public var connectionLine: String {
        switch keeper.phase {
        case .starting: session == nil ? "Starting…" : "Reconnecting…"
        case .owner: "Running jobs here"
        case .client(let owner): owner.kind == OwnerLock.app ? "Connected to the app" : "Connected to another terminal"
        case .unreachable: "Another copy of Scheduler has the jobs and is not answering"
        case .refused(let why): why
        case .stopped: "Stopped"
        }
    }

    // MARK: Requests

    private static let offline = "Scheduler is reconnecting. Try again in a moment."

    /// Sends a request and shows `failure`, with why, if it cannot be done.
    private func act(_ failure: String, _ work: @escaping @MainActor (any SchedulerSession) async throws -> Void) {
        guard let session, !session.isOver else {
            alertMessage = Self.offline
            return
        }
        pending += 1
        Task { @MainActor in
            defer { pending -= 1 }
            do {
                try await work(session)
            } catch let error as ControlError where error == .disconnected {
                alertMessage = Self.offline
            } catch {
                alertMessage = failure.isEmpty ? error.localizedDescription : "\(failure) \(error.localizedDescription)"
            }
        }
    }

    /// Waits until every request made so far has been answered.
    public func settled() async {
        while pending > 0 { try? await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: Selection

    /// The selected job's id, or nil when a group (or nothing) is shown.
    public var selection: String? {
        get { if case .job(let id) = shown { id } else { nil } }
        set {
            shown = newValue.map(Shown.job)
            // A job picked from anywhere is visible in the sidebar's tree.
            if let group = newValue.flatMap(Job.groupID(of:)) { expand(group) }
        }
    }

    /// The selected group's id, or nil when a job (or nothing) is shown.
    public var groupSelection: String? {
        get { if case .group(let id) = shown { id } else { nil } }
        set {
            shown = newValue.map(Shown.group)
            if let newValue { expand(newValue) }
        }
    }

    private var first: Shown? {
        guard let session else { return nil }
        return session.groups.first.map { .group($0.id) } ?? session.entries.first.map { .job($0.id) }
    }

    /// When what was shown is gone, shows the nearest thing that is still there: the job's group, or the first item.
    private func repairSelection() {
        guard !deleting, let session else { return }
        switch shown {
        case nil:
            // Nothing yet: the first job, as the app starts.
            shown = session.entries.first.map { .job($0.id) } ?? session.groups.first.map { .group($0.id) }
            return
        case .job(let id):
            guard session.entry(id) == nil else { return }
            if let group = Job.groupID(of: id), session.group(group) != nil {
                shown = .group(group)
                return
            }
        case .group(let id):
            guard session.group(id) == nil else { return }
        }
        shown = first
    }

    public var selectedEntry: JobEntry? { selection.flatMap { session?.entry($0) } }
    public var selectedGroup: GroupEntry? { groupSelection.flatMap { session?.group($0) } }

    /// The group in play: the one shown, or the one the shown job is in.
    public var contextGroup: GroupEntry? {
        selectedGroup ?? selectedEntry?.groupID.flatMap { session?.group($0) }
    }

    public func isExpanded(_ groupID: String) -> Bool { !settings.collapsedGroups.contains(groupID) }

    private func expand(_ groupID: String) {
        guard settings.collapsedGroups.contains(groupID) else { return }
        settings.collapsedGroups.remove(groupID)
        shareSettings()
    }

    public func toggleExpanded(_ groupID: String) {
        if settings.collapsedGroups.contains(groupID) {
            settings.collapsedGroups.remove(groupID)
        } else {
            settings.collapsedGroups.insert(groupID)
        }
        shareSettings()
    }

    /// A preference all copies share was changed here: the others are told to read it again.
    public func shareSettings() {
        settings.flush()
        guard let session, !session.isOver else { return }
        Task { @MainActor in try? await session.settingsChanged() }
    }

    /// The sidebar's lines, top to bottom.
    public func sidebarRows(now: Date = .now) -> [SidebarRow] {
        guard let session else { return [] }
        return SidebarRow.rows(session, mode: sidebar, collapsed: settings.collapsedGroups, now: now)
    }

    /// Moves the selection to the line above or below in the sidebar, skipping headings.
    public func step(down: Bool) {
        let targets = sidebarRows().compactMap(\.target)
        guard !targets.isEmpty else { return }
        guard let shown, let index = targets.firstIndex(of: shown) else {
            show(down ? targets[0] : targets[targets.count - 1])
            return
        }
        let next = index + (down ? 1 : -1)
        if targets.indices.contains(next) { show(targets[next]) }
    }

    /// Shows a job or a group without unfolding anything, as moving through the list does.
    public func show(_ target: Shown) {
        shown = target
    }

    // MARK: Runs

    public func runs(of jobID: String) -> [RunRecord] { session?.runs[jobID] ?? [] }

    /// The run whose output is on screen: the picked one, or the newest.
    public func shownRun(of jobID: String) -> RunRecord? {
        let all = runs(of: jobID)
        if let picked = pickedRun[jobID], let run = all.first(where: { $0.id == picked }) { return run }
        return all.first
    }

    public func pick(run runID: String?, of jobID: String) {
        // Picking the newest run means "stay on the newest", so the next run takes over the view.
        pickedRun[jobID] = runID == runs(of: jobID).first?.id ? nil : runID
    }

    /// Moves to the run before (older) or after (newer) the one shown.
    public func step(_ jobID: String, older: Bool) {
        let all = runs(of: jobID)
        guard let shown = shownRun(of: jobID), let index = all.firstIndex(of: shown) else { return }
        let next = index + (older ? 1 : -1)
        guard all.indices.contains(next) else { return }
        pick(run: all[next].id, of: jobID)
    }

    public func canStep(_ jobID: String, older: Bool) -> Bool {
        let all = runs(of: jobID)
        guard let shown = shownRun(of: jobID), let index = all.firstIndex(of: shown) else { return false }
        return all.indices.contains(index + (older ? 1 : -1))
    }

    /// Where a run's output is, to read with `LogTail`.
    public func logURL(of run: RunRecord) -> URL {
        RunStore.logURL(support: locations.support, job: run.jobID, run: run.id)
    }

    public func runNow(_ jobID: String) {
        pickedRun[jobID] = nil
        follow = true
        act("The job could not be started.") { try await $0.run(jobID) }
    }

    public func stop(_ jobID: String) {
        act("The job could not be stopped.") { try await $0.stop(jobID) }
    }

    // MARK: Jobs

    /// Makes a new job, on its own or at the end of a group, and opens its settings.
    public func newJob(in groupID: String? = nil) {
        act("The job could not be created.") { [weak self] session in
            let job = try await session.createJob(in: groupID)
            self?.selection = job.id
            self?.tab = .configuration
        }
    }

    /// A job as it will be once every change asked for so far has been made. A change is built on
    /// this, not on the job as the session last reported it: otherwise two changes made quickly, one
    /// after the other, would lose the first.
    public func job(_ id: String) -> Job? {
        requested[id] ?? session?.entry(id)?.job
    }

    public func update(_ job: Job) {
        requested[job.id] = job
        act("The job file could not be saved.") { [weak self] session in
            defer {
                // Answered: unless a newer change is on its way, the session's word is the truth again.
                if self?.requested[job.id] == job { self?.requested[job.id] = nil }
            }
            try await session.update(job)
        }
    }

    public func setEnabled(_ jobID: String, _ enabled: Bool) {
        guard var job = job(jobID), job.enabled != enabled else { return }
        job.enabled = enabled
        update(job)
    }

    /// Puts back the last valid version of a broken file. `id` may be a job's or a group's.
    public func restoreLastValid(_ id: String) {
        act("The file could not be restored.") { try await $0.restoreLastValid(id) }
    }

    public func delete(_ entry: JobEntry) {
        guard let session else { return }
        let siblings = (entry.groupID.map { session.entries(in: $0) } ?? session.looseEntries).map(\.id)
        deleting = true
        act("The job could not be deleted.") { [weak self] session in
            defer {
                self?.deleting = false
                self?.repairSelection()
            }
            try await session.deleteJob(entry.id)
            guard let self else { return }
            forgetDocument(of: entry)
            pickedRun[entry.id] = nil
            guard selection == entry.id else { return }
            // Select a neighbour, so the screen is never left on nothing.
            let index = siblings.firstIndex(of: entry.id) ?? 0
            let remaining = siblings.filter { $0 != entry.id && session.entry($0) != nil }
            if !remaining.isEmpty {
                selection = remaining[min(index, remaining.count - 1)]
            } else if let groupID = entry.groupID, session.group(groupID) != nil {
                groupSelection = groupID
            } else {
                shown = session.entries.first.map { .job($0.id) } ?? session.groups.first.map { .group($0.id) }
            }
            tab = .runs
        }
    }

    private func forgetDocument(of entry: JobEntry) {
        guard let path = entry.job.scriptURL?.path else { return }
        if session?.entries.contains(where: { $0.job.scriptURL?.path == path }) != true {
            documents.removeValue(forKey: path)?.stopWatching()
        }
    }

    // MARK: Groups

    public func runGroup(_ id: String, mode: GroupRun.Mode = .inOrder) {
        for jobID in session?.group(id)?.jobIDs ?? [] { pickedRun[jobID] = nil }
        follow = true
        act("The group could not be started.") { try await $0.runGroup(id, mode: mode) }
    }

    public func stopGroup(_ id: String) {
        act("The group could not be stopped.") { try await $0.stopGroup(id) }
    }

    public func deleteGroup(_ group: GroupEntry) {
        guard let session else { return }
        let members = session.entries(in: group.id)
        let wasShown = groupSelection == group.id || selectedEntry?.groupID == group.id
        deleting = true
        act("The group could not be deleted.") { [weak self] session in
            defer {
                self?.deleting = false
                self?.repairSelection()
            }
            try await session.deleteGroup(group.id)
            guard let self else { return }
            for entry in members {
                forgetDocument(of: entry)
                pickedRun[entry.id] = nil
            }
            if settings.collapsedGroups.contains(group.id) {
                settings.collapsedGroups.remove(group.id)
                shareSettings()
            }
            if wasShown {
                shown = session.groups.first.map { .group($0.id) } ?? session.entries.first.map { .job($0.id) }
                tab = .runs
            }
        }
    }

    /// A job's id changed because it moved: what was picked for it follows.
    private func moved(_ old: String, to new: String) {
        guard old != new else { return }
        pickedRun[new] = pickedRun.removeValue(forKey: old)
        if selection == old { selection = new }
    }

    private static let busy = "Stop the job first: it cannot be moved while it is running."

    public func move(_ jobID: String, toGroup groupID: String) {
        act("The job could not be moved.") { [weak self] session in
            // The owner says where it went, and `moved` follows it.
            if try await session.move(jobID, toGroup: groupID) == nil { self?.alertMessage = Self.busy }
        }
    }

    public func removeFromGroup(_ jobID: String) {
        act("The job could not be taken out of its group.") { [weak self] session in
            if try await session.removeFromGroup(jobID) == nil { self?.alertMessage = Self.busy }
        }
    }

    /// Moves the job at `from` in a group's run order to `to`.
    public func reorder(_ groupID: String, from: Int, to: Int) {
        act("The order could not be changed.") { try await $0.reorder(group: groupID, from: from, to: to) }
    }

    // MARK: Names

    public func askForNewGroup(moving jobID: String? = nil) {
        namePrompt = NamePrompt(purpose: .newGroup(moving: jobID), text: "New group")
    }

    public func askToRename(job entry: JobEntry) {
        namePrompt = NamePrompt(purpose: .renameJob(entry.id), text: entry.job.name)
    }

    public func askToRename(group: GroupEntry) {
        namePrompt = NamePrompt(purpose: .renameGroup(group.id), text: group.name)
    }

    /// Acts on the name that was typed. An empty name leaves the question open.
    public func commitNamePrompt() {
        guard let prompt = namePrompt else { return }
        let name = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        namePrompt = nil
        act("The name could not be saved.") { [weak self] session in
            switch prompt.purpose {
            case .newGroup(let moving):
                guard let group = try await session.createGroup(name: name) else { return }
                if let moving {
                    if try await session.move(moving, toGroup: group) == nil { self?.alertMessage = Self.busy }
                } else {
                    self?.groupSelection = group
                }
            case .renameJob(let id):
                guard var job = session.entry(id)?.job, job.name != name else { return }
                job.name = name
                try await session.update(job)
            case .renameGroup(let id):
                guard session.group(id)?.name != name else { return }
                try await session.renameGroup(id, to: name)
            }
        }
    }

    // MARK: Scripts

    public func document(for entry: JobEntry) -> ScriptDocument? {
        entry.job.scriptURL.flatMap { documents[$0.path] }
    }

    public func openDocument(for entry: JobEntry) {
        guard let url = entry.job.scriptURL, documents[url.path] == nil else { return }
        let document = ScriptDocument(url: url)
        document.startWatching()
        documents[url.path] = document
    }

    public var currentDocument: ScriptDocument? { selectedEntry.flatMap { document(for: $0) } }

    public var unsavedDocuments: [ScriptDocument] { documents.values.filter(\.isDirty) }

    public func save(_ document: ScriptDocument) {
        do {
            try document.save()
        } catch {
            alertMessage = "The script could not be saved. \(error.localizedDescription)"
        }
    }

    /// Looks at every open script and the jobs folder again, in case a change notice was missed.
    public func refreshFromDisk() {
        for document in documents.values { document.diskChanged() }
        guard let session, !session.isOver else { return }
        Task { @MainActor in try? await session.reload() }
    }

    /// The file that holds a job or a group.
    public func fileURL(of entry: JobEntry) -> URL { locations.jobs.appendingPathComponent(entry.fileName) }
    public func fileURL(of group: GroupEntry) -> URL { locations.jobs.appendingPathComponent(group.fileName) }

    /// How many jobs are running, for the question asked before quitting.
    public var runningCount: Int { session?.state.running.count ?? 0 }
}
