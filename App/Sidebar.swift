import SchedulerCore
import SwiftUI

/// The left pane: a switch between the groups with their jobs, and every job by what it did last.
struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window's close, minimise and zoom buttons.
            Color.clear.frame(height: 36)

            SidebarSwitch(mode: $model.sidebar, running: model.engine.runner.running.count)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 2)

            Group {
                switch model.sidebar {
                case .groups: GroupTree()
                case .activity: ActivityList()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            SidebarFooter()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
    }
}

private struct SidebarFooter: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    private let statuses: [JobStatus] = [.running, .failed, .succeeded, .stopped, .paused, .new, .fileError]

    var body: some View {
        let count = model.engine.jobs.entries.count
        VStack(spacing: 0) {
            Rectangle().fill(Theme.cardBorder).frame(height: 1)
            if model.filterExpanded {
                controls
                    .padding(.top, 10)
                    .onAppear { focused = true }
                    .onChange(of: model.filterFocusRequest) { focused = true }
            }
            HStack(spacing: 6) {
                if model.settings.mcpEnabled {
                    MCPFooter()
                } else {
                    Text(count == 1 ? "1 job" : "\(count) jobs")
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    if model.filterExpanded { model.filterExpanded = false }
                    else { model.showFilters() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.filterExpanded ? "chevron.down" : "magnifyingglass")
                        Text("Filter")
                        if model.filtering {
                            Text("\(model.activeFilterCount)")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(Theme.accent, in: Circle())
                        }
                    }
                    .foregroundStyle(model.filtering || model.filterExpanded ? Theme.accentText : Theme.secondary)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(model.filterExpanded ? "Hide filters without clearing them" : "Filter jobs (⇧⌘F)")
                .accessibilityLabel(model.filterExpanded ? "Hide job filters" : "Show job filters")
                .accessibilityValue("\(model.activeFilterCount) active")
            }
            .font(Theme.caption)
        }
        .padding(.horizontal, 12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func title(_ status: JobStatus) -> String {
        switch status {
        case .new: "Not run yet"
        case .succeeded: "Succeeded"
        default: status.badge
        }
    }

    private var controls: some View {
        @Bindable var model = model
        let count = model.engine.jobs.entries.count { model.matches($0) }
        return VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                TextField("Filter jobs…", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onExitCommand { model.clearFilters() }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(6)
            .background(Theme.track, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? Theme.accent : Color.clear))
            HStack(spacing: 4) {
                Menu {
                    Picker("Status", selection: $model.statusFilter) {
                        Text("All jobs").tag(nil as JobStatus?)
                        ForEach(statuses, id: \.self) { status in
                            Text(title(status)).tag(Optional(status))
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Text(model.statusFilter.map(title) ?? "All jobs")
                        .foregroundStyle(model.statusFilter == nil ? Theme.secondary : Theme.accentText)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Filter by status")
                Spacer(minLength: 0)
                Text(count == 1 ? "1 match" : "\(count) matches")
                    .lineLimit(1).foregroundStyle(Theme.secondary)
            }
            .font(Theme.caption)
        }
    }
}

private struct NoMatches: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack {
            Text("No matching jobs").foregroundStyle(Theme.secondary)
            Button("Clear filters") { model.clearFilters() }.buttonStyle(.link)
        }.frame(maxWidth: .infinity).padding(.top, 14)
    }
}

/// While MCP is on: whether agents can reach Scheduler, at a glance. A click opens its settings.
struct MCPFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    private var look: (color: Color, text: String, help: String) {
        let service = model.mcp
        switch service.state {
        case .listening(let port):
            let count = service.helperConnections
            let text = count == 0 ? "MCP on" : "MCP on · \(count) connected"
            return (Theme.ok, text, "Agents can connect: through the scheduler-mcp command, or over HTTP at 127.0.0.1:\(port).")
        case .commandOnly(_, let problem):
            return (Theme.run, "MCP on · no HTTP", "\(problem) The scheduler-mcp command still works; the port is tried again every few seconds.")
        case .failed(let why):
            return (Theme.fail, "MCP not running", why)
        case .starting, .off:
            return (Theme.switchOff, "MCP starting…", "MCP is starting.")
        }
    }

    var body: some View {
        let look = look
        Button {
            model.settingsTab = .mcp
            openSettings()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(look.color).frame(width: 7, height: 7)
                ViewThatFits(in: .horizontal) {
                    Text(look.text).fixedSize()
                    Text(look.text.components(separatedBy: " · ").first ?? "MCP").fixedSize()
                    Text("MCP")
                }
                .font(Theme.caption)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(look.text). \(look.help)")
        .accessibilityLabel("\(look.text). \(look.help)")
        .accessibilityHint("Opens the MCP settings")
    }
}

/// "Groups | Activity", with a count of what is running beside Activity.
struct SidebarSwitch: View {
    @Binding var mode: SidebarMode
    let running: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SidebarMode.allCases) { item in
                Button {
                    mode = item
                } label: {
                    HStack(spacing: 6) {
                        Text(item.rawValue)
                        if item == .activity, running > 0 {
                            RunningCount(count: running)
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(mode == item ? Theme.segment : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item == .activity && running > 0 ? "Activity, \(running) running" : item.rawValue)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.track, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// An amber dot and a number: how many jobs are running.
struct RunningCount: View {
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Theme.run)
                .frame(width: 7, height: 7)
            Text("\(count)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.warningText)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) running")
    }
}

/// A small heading in the sidebar: "JOBS", "RUNNING", "TODAY".
struct SidebarHeading: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.44)
            .foregroundStyle(Theme.secondary)
            .line(11)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Groups

/// The groups, each with its jobs in run order, then the jobs that are in no group.
struct GroupTree: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.engine.jobs
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SidebarHeading(title: "Jobs")
                Spacer()
                Button {
                    showAddMenu()
                } label: {
                    Glyph(.plus)
                        .foregroundStyle(Theme.text)
                        .frame(width: 24, height: 24)
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New job or group")
                .help("New job or group")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 2) {
                    if model.filtering && model.visibleGroups.isEmpty && !store.looseEntries.contains(where: { model.matches($0) }) { NoMatches() }
                    ForEach(model.visibleGroups) { group in
                        let members = model.members(group)
                        let open = model.isExpanded(group.id)
                        GroupRow(
                            group: group, expanded: open, selected: model.groupSelection == group.id,
                            running: members.filter { model.engine.isRunning($0.id) }.count,
                            failed: members.filter { model.engine.status(of: $0.id) == .failed }.count,
                            toggle: { model.toggleExpanded(group.id) },
                            select: { model.groupSelection = group.id }
                        )
                        .contextMenu { GroupMenuItems(model: model, group: group) }
                        if open, !members.isEmpty {
                            if model.filtering {
                                ForEach(members) { entry in
                                    JobRow(entry: entry, status: model.engine.status(of: entry.id),
                                           selected: model.selection == entry.id, indent: 28) { model.selection = entry.id }
                                        .contextMenu { JobMenuItems(model: model, entry: entry) }
                                }
                            } else {
                                GroupMembers(groupID: group.id, entries: members)
                            }
                        }
                    }
                    ForEach(store.looseEntries.filter { model.matches($0) }) { entry in
                        JobRow(
                            entry: entry, status: model.engine.status(of: entry.id),
                            selected: entry.id == model.selection
                        ) {
                            model.selection = entry.id
                        }
                        .contextMenu { JobMenuItems(model: model, entry: entry) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand(perform: move)
        }
    }

    private func showAddMenu() {
        var items = [Popup.Item(title: "New job") { model.newJob() }]
        if let group = model.contextGroup, group.hasValidSettings {
            items.append(Popup.Item(title: "New job in “\(group.name)”") { model.newJob(in: group.id) })
        }
        items.append(Popup.Item(title: "New group…", separated: true) { model.askForNewGroup() })
        Popup.show(items)
    }

    /// What the arrow keys step through: every row on show, top to bottom.
    private var visible: [Shown] {
        let store = model.engine.jobs
        var rows: [Shown] = []
        for group in model.visibleGroups {
            rows.append(.group(group.id))
            if model.isExpanded(group.id) { rows += model.members(group).map { .job($0.id) } }
        }
        return rows + store.looseEntries.filter { model.matches($0) }.map { .job($0.id) }
    }

    private func move(_ direction: MoveCommandDirection) {
        let rows = visible
        guard let shown = model.shown, let index = rows.firstIndex(of: shown) else {
            if direction == .down { model.shown = rows.first ?? model.shown }
            return
        }
        switch direction {
        case .up where index > 0: show(rows[index - 1])
        case .down where index < rows.count - 1: show(rows[index + 1])
        case .left:
            if case .group(let id) = shown, model.isExpanded(id) { model.toggleExpanded(id) }
        case .right:
            if case .group(let id) = shown, !model.isExpanded(id) { model.toggleExpanded(id) }
        default: break
        }
    }

    /// Shows a row without unfolding anything: stepping past a folded group leaves it folded.
    private func show(_ row: Shown) {
        model.shown = row
    }
}

/// One group in the tree: a chevron that folds it, its name, and what its jobs are doing while it is folded.
struct GroupRow: View {
    let group: GroupEntry
    let expanded: Bool
    let selected: Bool
    let running: Int
    let failed: Int
    let toggle: () -> Void
    let select: () -> Void

    @State private var hovering = false

    private var count: Int { group.jobIDs.count }

    private var spoken: String {
        var parts = [group.name, count == 1 ? "1 job" : "\(count) jobs"]
        if group.error != nil { parts.append("File error") }
        if running > 0 { parts.append("\(running) running") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                Glyph(.chevronRight)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 22, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Collapse \(group.name)" : "Expand \(group.name)")

            Button(action: select) {
                HStack(spacing: 8) {
                    Glyph(.folder)
                        .foregroundStyle(Theme.secondary)
                    Text(group.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if group.error != nil {
                        Text("File error")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.fail)
                            .fixedSize()
                    } else if !expanded {
                        // Folded, the row says what is going on inside.
                        if running > 0 { RunningCount(count: running) }
                        if failed > 0 {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Theme.fail)
                                    .frame(width: 7, height: 7)
                                Text("\(failed)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Theme.fail)
                                    .monospacedDigit()
                            }
                        }
                        if running == 0, failed == 0 {
                            Text("\(count)")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .padding(.leading, 2)
                .padding(.trailing, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        }
        .background(
            selected ? Theme.selection : hovering ? Theme.selection.opacity(0.45) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .onHover { hovering = $0 }
    }
}

/// Where a row being dragged would land among rows of one height.
struct RowDrag: Equatable {
    /// The row that was picked up.
    var from: Int
    /// How far the pointer has moved down since.
    var offset: CGFloat = 0

    /// The position the row would take if dropped now.
    func target(count: Int, pitch: CGFloat) -> Int {
        min(max(from + Int((offset / pitch).rounded()), 0), max(count - 1, 0))
    }

    /// Where to draw the line that marks the drop: the top of the gap the row would move into, or nil if it would stay put.
    func gap(count: Int, pitch: CGFloat) -> CGFloat? {
        let target = target(count: count, pitch: pitch)
        guard target != from else { return nil }
        return CGFloat(target > from ? target + 1 : target) * pitch
    }
}

/// A group's jobs in the tree. Dragging one up or down changes the group's run order.
struct GroupMembers: View {
    @Environment(AppModel.self) private var model
    let groupID: String
    let entries: [JobEntry]

    @State private var drag: RowDrag?

    /// A row and the space under it.
    static let pitch: CGFloat = JobRow.height + 2

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                JobRow(
                    entry: entry, status: model.engine.status(of: entry.id),
                    selected: entry.id == model.selection, indent: 28
                ) {
                    model.selection = entry.id
                }
                .opacity(drag?.from == index ? 0.35 : 1)
                // A click picks the job; a drag up or down moves it in the run order.
                .overlay {
                    RowHandle(
                        name: "row:\(entry.id)",
                        onClick: { model.selection = entry.id },
                        onChanged: { drag = RowDrag(from: index, offset: $0) },
                        onEnded: { offset in
                            drag = nil
                            let target = RowDrag(from: index, offset: offset).target(count: entries.count, pitch: Self.pitch)
                            if target != index { model.reorder(groupID, from: index, to: target) }
                        }
                    )
                }
                .contextMenu { JobMenuItems(model: model, entry: entry) }
            }
        }
        .overlay(alignment: .topLeading) {
            if let drag, entries.indices.contains(drag.from) {
                // Each placed from the top of the list. The lifted row is set in from the left,
                // so the start of the line shows beside it wherever it floats.
                ZStack(alignment: .topLeading) {
                    if let gap = drag.gap(count: entries.count, pitch: Self.pitch) {
                        DropLine()
                            .padding(.leading, 24)
                            .padding(.trailing, 4)
                            // Centred in the space between two rows.
                            .offset(y: gap - 1 - DropLine.height / 2)
                    }
                    JobRowFace(store: model.engine.jobs, entry: entries[drag.from], status: model.engine.status(of: entries[drag.from].id))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Theme.raised)
                                .shadow(color: .black.opacity(0.24), radius: 14, y: 10)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(0.08)))
                        // In the dark appearance a light edge sets the lifted row apart.
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.raisedBorder))
                        .padding(.leading, 60)
                        .offset(y: CGFloat(drag.from) * Self.pitch + drag.offset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The accent line, with a ring at its start, that marks where a dragged job would be dropped.
struct DropLine: View {
    /// The colour inside the ring: whatever the line is drawn over.
    var ring: Color = Theme.sidebar

    static let height: CGFloat = 8

    var body: some View {
        HStack(spacing: -2) {
            Circle()
                .fill(ring)
                .overlay(Circle().strokeBorder(Theme.accent, lineWidth: 2))
                .frame(width: 8, height: 8)
            Capsule()
                .fill(Theme.accent)
                .frame(height: 2)
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: Jobs

/// What a job row says under the job's name.
enum JobRowDetail {
    /// When it runs: "Every 15 min", "Manual".
    case schedule
    /// What it did last, and the group it is in: "09:30 · Certificates".
    case activity(latest: RunRecord?, group: String?)
}

/// The status dot, name, second line and badge of a job row, without the button around them.
struct JobRowFace: View {
    let store: JobStore
    let entry: JobEntry
    let status: JobStatus
    var detail: JobRowDetail = .schedule

    private var problem: String? {
        if entry.error != nil, !entry.hasValidSettings { return "Cannot run until the file is fixed" }
        if entry.job.run.isEmpty { return "No script chosen" }
        return nil
    }

    /// The second line as plain words, for VoiceOver and for rows that do not tick.
    var subtitle: String {
        switch detail {
        case .schedule:
            return problem ?? store.summary(entry.job)
        case .activity(let latest, let group):
            let what: String
            if let latest {
                what = latest.status == .running ? "Running" : ScheduleText.lastRan(latest.start, now: .now, calendar: .current)
            } else {
                what = problem ?? "Not run yet"
            }
            return [what, group].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(status: status)
                .padding(.bottom, 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.job.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .line()
                secondLine
                    .help(store.details(entry.job))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .line(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !status.badge.isEmpty {
                Text(status.badge)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(status.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder private var secondLine: some View {
        if case .activity(let latest?, let group) = detail, latest.status == .running {
            // A run in progress counts up.
            TimelineView(.periodic(from: latest.start, by: 1)) { context in
                Text([ScheduleText.running(context.date.timeIntervalSince(latest.start)), group].compactMap { $0 }.joined(separator: " · "))
                    .monospacedDigit()
            }
        } else {
            Text(subtitle)
        }
    }
}

struct JobRow: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry
    let status: JobStatus
    let selected: Bool
    /// How far in the row starts: further for a job inside a group.
    var indent: CGFloat = 8
    var detail: JobRowDetail = .schedule
    let select: () -> Void

    @State private var hovering = false

    /// Two lines of text and the space above and below them.
    static let height: CGFloat = 13 * 1.4 + 12 * 1.4 + 14

    var body: some View {
        let face = JobRowFace(store: model.engine.jobs, entry: entry, status: status, detail: detail)
        Button(action: select) {
            face
                .padding(.leading, indent)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .background(
                    selected ? Theme.selection : hovering ? Theme.selection.opacity(0.45) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.job.name), \(face.subtitle), \(status.spoken)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Activity

/// Every job, whichever group it is in, sorted by what it did last.
enum Activity {
    enum Bucket: String, CaseIterable {
        case running = "Running"
        case today = "Today"
        case earlier = "Earlier"
        case never = "Not run yet"
    }

    struct Item: Identifiable {
        let entry: JobEntry
        let latest: RunRecord?
        let bucket: Bucket

        var id: String { entry.id }
    }

    /// Running first, then by when each job last ran, newest first; jobs that have never run come last, by name.
    @MainActor
    static func items(_ engine: Engine, now: Date = .now, calendar: Calendar = .current) -> [Item] {
        let items = engine.jobs.entries.map { entry -> Item in
            let latest = engine.runs.latest(entry.id)
            let bucket: Bucket
            if let latest {
                bucket = latest.status == .running ? .running : calendar.isDate(latest.start, inSameDayAs: now) ? .today : .earlier
            } else {
                bucket = .never
            }
            return Item(entry: entry, latest: latest, bucket: bucket)
        }
        func rank(_ bucket: Bucket) -> Int { Bucket.allCases.firstIndex(of: bucket) ?? 0 }
        return items.sorted { a, b in
            if a.bucket != b.bucket { return rank(a.bucket) < rank(b.bucket) }
            if let first = a.latest, let second = b.latest, first.start != second.start { return first.start > second.start }
            return (a.entry.job.name.lowercased(), a.entry.id) < (b.entry.job.name.lowercased(), b.entry.id)
        }
    }
}

struct ActivityList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Looked at again each minute, so a run from just before midnight moves from Today to Earlier.
        TimelineView(.everyMinute) { context in
            let items = Activity.items(model.engine, now: context.date).filter { model.matches($0.entry) }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Activity.Bucket.allCases, id: \.self) { bucket in
                        let rows = items.filter { $0.bucket == bucket }
                        if !rows.isEmpty {
                            SidebarHeading(title: bucket.rawValue)
                                .padding(.horizontal, 8)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                            ForEach(rows) { item in
                                JobRow(
                                    entry: item.entry, status: model.engine.status(of: item.entry.id),
                                    selected: item.entry.id == model.selection,
                                    detail: .activity(latest: item.latest, group: groupName(item.entry))
                                ) {
                                    model.selection = item.entry.id
                                }
                                .contextMenu { JobMenuItems(model: model, entry: item.entry) }
                            }
                        }
                    }
                    if items.isEmpty && model.filtering { NoMatches() } else if items.isEmpty {
                        Text("No jobs yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 12)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                guard let index = items.firstIndex(where: { $0.entry.id == model.selection }) else {
                    if direction == .down, let first = items.first { model.selection = first.id }
                    return
                }
                switch direction {
                case .up where index > 0: model.selection = items[index - 1].entry.id
                case .down where index < items.count - 1: model.selection = items[index + 1].entry.id
                default: break
                }
            }
        }
    }

    private func groupName(_ entry: JobEntry) -> String? {
        entry.groupID.flatMap { model.engine.jobs.group($0)?.name }
    }
}

// MARK: Menus

/// The actions for one job: the right-click menu on a job anywhere, and the Job menu.
struct JobMenuItems: View {
    let model: AppModel
    let entry: JobEntry

    var body: some View {
        let running = model.engine.isRunning(entry.id)
        if running {
            Button("Stop") { model.stop(entry.id) }
        } else {
            Button("Run now") { model.runNow(entry.id) }
                .disabled(!entry.hasValidSettings || entry.job.scriptURL == nil)
        }
        Divider()
        Button("Reveal script in Finder") { model.revealScript(entry) }
            .disabled(entry.job.scriptURL == nil)
        Button("Open script in editor") { model.openScriptInEditor(entry) }
            .disabled(entry.job.scriptURL == nil)
        Divider()
        Menu("Move to group") {
            ForEach(model.engine.jobs.groups.filter { $0.id != entry.groupID }) { group in
                Button(group.name) { model.move(entry.id, toGroup: group.id) }
                    .disabled(!group.hasValidSettings)
            }
            if model.engine.jobs.groups.contains(where: { $0.id != entry.groupID }) { Divider() }
            Button("New group…") { model.askForNewGroup(moving: entry.id) }
        }
        .disabled(running || !entry.hasValidSettings)
        if entry.groupID != nil {
            Button("Remove from group") { model.removeFromGroup(entry.id) }
                .disabled(running || !entry.hasValidSettings)
        }
        Divider()
        Button("Rename…") { model.askToRename(job: entry) }
            .disabled(!entry.hasValidSettings)
        Button("Delete…", role: .destructive) { model.deleteCandidate = entry }
    }
}

/// The actions for one group: its right-click menu, and the Group menu.
struct GroupMenuItems: View {
    let model: AppModel
    let group: GroupEntry

    var body: some View {
        if model.engine.isRunningGroup(group.id) {
            Button("Stop") { model.stopGroup(group.id) }
        } else {
            Button("Run all in order") { model.runGroup(group.id) }
                .disabled(!group.hasValidSettings || group.jobIDs.isEmpty)
            Button("Run all together") { model.runGroup(group.id, mode: .together) }
                .disabled(!group.hasValidSettings || group.jobIDs.isEmpty)
        }
        Divider()
        Button("New job in this group") { model.newJob(in: group.id) }
            .disabled(!group.hasValidSettings)
        Divider()
        Button("Reveal file in Finder") { model.revealFile(group.id) }
        Button("Open file in editor") { model.openInEditor(model.engine.jobs.fileURL(for: group.id)) }
        Divider()
        Button("Rename…") { model.askToRename(group: group) }
            .disabled(!group.hasValidSettings)
        Button("Delete…", role: .destructive) { model.deleteGroupCandidate = group }
    }
}
