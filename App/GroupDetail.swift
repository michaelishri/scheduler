import SchedulerCore
import SwiftUI

/// The main pane for a group: its jobs in run order, and the button that runs them one after another.
struct GroupDetail: View {
    @Environment(AppModel.self) private var model
    let group: GroupEntry
    @State private var addingDescription = false

    var body: some View {
        let entries = model.engine.jobs.entries(in: group.id)
        let run = model.engine.groupRuns[group.id]
        VStack(alignment: .leading, spacing: 0) {
            // Title, the group's file and the main action.
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(group.name)
                            .font(.system(size: 20, weight: .bold))
                            .tracking(-0.2)
                            .lineLimit(1)
                            .frame(height: 28)
                            .accessibilityAddTraits(.isHeader)
                        DescriptionInfo(text: group.description)
                    }
                    Text(Job.abbreviate(model.engine.jobs.fileURL(for: group.id)))
                        .font(Theme.mono())
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .line(12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if run != nil {
                        Button {
                            model.stopGroup(group.id)
                        } label: {
                            HStack(spacing: 7) {
                                Glyph(.stop)
                                Text("Stop")
                            }
                        }
                        .buttonStyle(FilledButtonStyle(color: Theme.failFill, minWidth: 98, leading: 11))
                        .help(run?.mode == .together ? "Stop every job this started" : "Stop the job that is running and leave the rest")
                    } else {
                        SplitButton(
                            name: "split:run-group", menuHelp: "Other ways to run this group",
                            action: { model.runGroup(group.id) },
                            menu: {
                                [
                                    Popup.Item(title: "Run all in order") { model.runGroup(group.id) },
                                    Popup.Item(title: "Run all together") { model.runGroup(group.id, mode: .together) },
                                ]
                            }
                        ) {
                            HStack(spacing: 7) {
                                Glyph(.play)
                                Text("Run all in order")
                            }
                            .help("Run these jobs one after another, top to bottom")
                        }
                        .disabled(!group.hasValidSettings || entries.isEmpty)
                    }
                }
                // Level with the middle of the title and path.
                .padding(.top, 9)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            GroupSummary(group: group, entries: entries, run: run)
                .padding(.horizontal, 24)

            if group.error != nil {
                GroupFileErrorBanner(group: group)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if group.hasValidSettings {
                        if addingDescription || !group.description.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                DescriptionEditor(value: group.description) { text in
                                    do {
                                        try model.engine.jobs.updateGroup(group.id, description: text)
                                        addingDescription = false
                                    } catch { model.alertMessage = error.localizedDescription }
                                }
                            }
                        } else {
                            Button("Add description") { addingDescription = true }
                                .buttonStyle(.link)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Jobs")
                            .font(Theme.heading)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if entries.count > 1 {
                            Text("Drag to change the order.")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .frame(height: 18.8)

                    if entries.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(group.hasValidSettings ? "No jobs in this group yet." : "The jobs cannot be shown until the file is fixed.")
                                .foregroundStyle(Theme.secondary)
                            if group.hasValidSettings {
                                Button("New job") { model.newJob(in: group.id) }
                                    .buttonStyle(OutlineButtonStyle())
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder))
                    } else {
                        GroupJobList(group: group, entries: entries, run: run)
                        Text("Run all in order starts these one after another, top to bottom, and stops at the first failure. Run all together, under the arrow, starts them all at once. Jobs can also have their own start triggers.")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                            .paragraph(12)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The band under the title: how many jobs, how they last went, and what comes next.
struct GroupSummary: View {
    @Environment(AppModel.self) private var model
    let group: GroupEntry
    let entries: [JobEntry]
    let run: GroupRun?

    private var count: String {
        entries.isEmpty ? "No jobs" : entries.count == 1 ? "1 job" : "\(entries.count) jobs"
    }

    private var note: (text: String, color: Color, dot: Bool)? {
        if let run, run.mode == .together {
            return ("Running together · \(run.pending.count) of \(run.runIDs.count) still running", Theme.warningText, true)
        }
        if let run {
            let position = min(run.index + 1, run.jobIDs.count)
            return ("Running in order · job \(position) of \(run.jobIDs.count)", Theme.warningText, true)
        }
        let running = entries.filter { model.engine.isRunning($0.id) }.count
        if running > 0 { return ("\(running) running", Theme.warningText, false) }
        let latest = entries.map { model.engine.runs.latest($0.id)?.status }
        let failed = latest.filter { $0 == .failed }.count
        if failed > 0 { return ("\(failed) failed last time", Theme.fail, false) }
        if !entries.isEmpty, latest.allSatisfy({ $0 == .succeeded }) { return ("All succeeded last time", Theme.ok, false) }
        return nil
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            // In a narrow pane the words at the far end get shorter before anything is cut off.
            let ending = trailing(now: context.date)
            ViewThatFits(in: .horizontal) {
                row(ending.full)
                row(ending.short)
                row(nil)
            }
        }
        .frame(minHeight: 30)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.band, in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ ending: String?) -> some View {
        HStack(spacing: 16) {
            Text(count)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            if let note {
                HStack(spacing: 6) {
                    if note.dot {
                        Circle()
                            .fill(Theme.run)
                            .frame(width: 7, height: 7)
                    }
                    Text(note.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(note.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let ending {
                Text(ending)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// What the far end says, in full and in fewer words.
    private func trailing(now: Date) -> (full: String, short: String) {
        if let run {
            // A group has no schedule of its own, so someone started this: at the window, or an agent over MCP.
            let started = "Started \(ScheduleText.lastRan(run.started, now: now, calendar: .current))"
            return ("\(started) by \(run.byAgent ? "an agent" : "hand")", started)
        }
        let next = entries
            .compactMap { entry in model.engine.scheduler.nextRuns[entry.id].map { (entry, $0) } }
            .min { $0.1 < $1.1 }
        guard let next else {
            let waiting = entries.contains { $0.job.enabled && $0.job.startTriggers.contains { $0.source != nil } }
            let text = waiting ? "Waiting for success" : "No scheduled runs"
            return (text, text)
        }
        let when = ScheduleText.next(next.1, now: now, calendar: .current)
        return ("Next: \(next.0.job.name), \(when)", "Next: \(when)")
    }
}

struct GroupFileErrorBanner: View {
    @Environment(AppModel.self) private var model
    let group: GroupEntry

    private var detail: String {
        let problem = group.error?.description ?? ""
        if group.hasValidSettings {
            return "\(problem) Scheduler is still using the last valid version of this group."
        }
        return "\(problem) The group cannot be used until the file is fixed."
    }

    var body: some View {
        Banner(kind: .error, title: "\(group.fileName) has an error", detail: detail) {
            if group.hasValidSettings {
                Button("Restore last valid file") { model.restoreLastValid(group.id) }
                    .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder))
            }
            Button(model.externalEditorLabel) { model.openInEditor(model.engine.jobs.fileURL(for: group.id)) }
                .buttonStyle(OutlineButtonStyle(border: Theme.fieldBorder))
        }
    }
}

/// The group's jobs as a numbered list. Dragging a row by its grip changes the run order.
struct GroupJobList: View {
    @Environment(AppModel.self) private var model
    let group: GroupEntry
    let entries: [JobEntry]
    let run: GroupRun?

    @State private var drag: RowDrag?
    @Environment(\.paneWidth) private var paneWidth

    /// A row and the line under it.
    static let pitch: CGFloat = GroupJobRow.height + 1
    /// The narrowest pane that still has room for the "Next run" column beside a readable name.
    static let roomForNext: CGFloat = 660

    var body: some View {
        let showsNext = paneWidth >= Self.roomForNext
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Over the grip, the number and the status dot.
                Color.clear.frame(width: 48, height: 1)
                Text("Job")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Last run")
                    .frame(width: GroupJobRow.lastWidth, alignment: .leading)
                if showsNext {
                    Text("Next run")
                        .frame(width: GroupJobRow.nextWidth, alignment: .leading)
                }
                Color.clear.frame(width: 26, height: 1)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .lineLimit(1)
            .frame(height: 11 * 1.4)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .background(Theme.cardHeader)
            .accessibilityHidden(true)
            Rectangle().fill(Theme.cardBorder).frame(height: 1)

            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    GroupJobRow(
                        entry: entry, number: index + 1, step: run?.step(of: entry.id),
                        stepRun: run?.runIDs[entry.id].flatMap { model.engine.runs.run($0, job: entry.id) },
                        canDrag: entries.count > 1 && group.hasValidSettings, showsNext: showsNext,
                        drag: Binding(
                            get: { drag?.from == index ? drag : nil },
                            set: { drag = $0 }
                        ),
                        drop: { dropped in
                            let target = dropped.target(count: entries.count, pitch: Self.pitch)
                            if target != index { model.reorder(group.id, from: index, to: target) }
                        }
                    )
                    .opacity(drag?.from == index ? 0.35 : 1)
                    .contextMenu { JobMenuItems(model: model, entry: entry) }
                    Rectangle()
                        .fill(index < entries.count - 1 ? Theme.rowLine : Color.clear)
                        .frame(height: 1)
                }
            }
            .overlay(alignment: .topLeading) {
                if let drag, entries.indices.contains(drag.from) {
                    // Each placed from the top of the list. The lifted row is set in from the left,
                    // so the start of the line shows beside it wherever it floats.
                    ZStack(alignment: .topLeading) {
                        if let gap = drag.gap(count: entries.count, pitch: Self.pitch) {
                            DropLine(ring: Theme.surface)
                                .padding(.horizontal, 4)
                                // On the line between two rows.
                                .offset(y: gap - 0.5 - DropLine.height / 2)
                        }
                        GroupJobRow(
                            entry: entries[drag.from], number: drag.from + 1, step: run?.step(of: entries[drag.from].id),
                            stepRun: nil, canDrag: false, showsNext: showsNext, drag: .constant(nil), drop: { _ in }
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Theme.raised)
                                .shadow(color: .black.opacity(0.24), radius: 14, y: 10)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(0.08)))
                        // In the dark appearance a light edge sets the lifted row apart.
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.raisedBorder))
                        .padding(.leading, 44)
                        .offset(y: CGFloat(drag.from) * Self.pitch + drag.offset)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                }
            }
        }
        // The border sits around the rows, not over them.
        .padding(1)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardBorder))
    }
}

/// One job on a group's page: its place in the order, how it last went, when it runs next, and a button to run it alone.
struct GroupJobRow: View {
    @Environment(AppModel.self) private var model
    let entry: JobEntry
    let number: Int
    /// Where the job stands in a run in order that is going on, if one is.
    let step: GroupRun.Step?
    /// The run that run in order started for it, once it has.
    let stepRun: RunRecord?
    let canDrag: Bool
    /// False when the pane is too narrow for the "Next run" column.
    var showsNext = true
    @Binding var drag: RowDrag?
    let drop: (RowDrag) -> Void

    static let height: CGFloat = 13 * 1.4 + 12 * 1.4 + 16
    /// Wide enough for "Failed · Tue 15 Dec 02:00".
    static let lastWidth: CGFloat = 190
    static let nextWidth: CGFloat = 140

    var body: some View {
        let status = model.engine.status(of: entry.id)
        let running = status == .running
        HStack(spacing: 10) {
            Glyph(.grip)
                .foregroundStyle(Theme.switchOff)
                .opacity(canDrag ? 1 : 0.35)
                .frame(width: 8, height: 35)
                .overlay {
                    if canDrag {
                        RowHandle(
                            name: "grip:\(entry.id)", grabCursor: true,
                            onChanged: { drag = RowDrag(from: number - 1, offset: $0) },
                            onEnded: { offset in
                                drag = nil
                                drop(RowDrag(from: number - 1, offset: offset))
                            }
                        )
                        // A wider target than the six dots themselves.
                        .padding(.horizontal, -7)
                        .help("Drag to change the order")
                    }
                }
                .accessibilityHidden(true)
            Text("\(number)")
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
                .frame(width: 12, alignment: .trailing)
            StatusDot(status: status)
            Button {
                model.selection = entry.id
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.job.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .line()
                    Text(schedule)
                        .help(model.engine.jobs.details(entry.job))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .line(12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(number). \(entry.job.name), \(schedule)")
            .accessibilityHint("Opens this job")

            last(running: running)
                .lineLimit(1)
                .monospacedDigit()
                .frame(width: Self.lastWidth, alignment: .leading)
            if showsNext {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(next(now: context.date))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .monospacedDigit()
                }
                .frame(width: Self.nextWidth, alignment: .leading)
            }

            Button {
                if running { model.stop(entry.id) } else { model.runNow(entry.id) }
            } label: {
                Glyph(running ? .stop : .play, scale: 0.85)
                    .foregroundStyle(Theme.text)
                    // A triangle looks centred a touch to the right of its box's middle.
                    .offset(x: running ? 0 : 1)
                    .frame(width: 26, height: 26)
                    .background(Theme.control, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.buttonBorder))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!running && (!entry.hasValidSettings || entry.job.scriptURL == nil))
            .accessibilityLabel(running ? "Stop \(entry.job.name)" : "Run \(entry.job.name) now")
            .help(running ? "Stop \(entry.job.name)" : "Run \(entry.job.name) now")
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: Self.height)
    }

    private var schedule: String {
        if entry.job.run.isEmpty { return "No script chosen" }
        return model.engine.jobs.summary(entry.job)
    }

    /// "Today 01:30 · 41.0s", "Failed · Today 03:00", and during a run in order "Done · 52.0s", "Running · 18s" or "Waiting".
    @ViewBuilder private func last(running: Bool) -> some View {
        let latest = model.engine.runs.latest(entry.id)
        if running, let latest {
            TimelineView(.periodic(from: latest.start, by: 1)) { context in
                Text("Running · \(ScheduleText.running(context.date.timeIntervalSince(latest.start)))")
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.warningText)
            }
        } else if step == .waiting || (step == .current && stepRun == nil) {
            Text("Waiting")
                .foregroundStyle(Theme.secondary)
        } else if step == .done, let stepRun, stepRun.status == .succeeded {
            Text("Done · \(stepRun.duration.map { ScheduleText.duration($0) } ?? "–")")
                .fontWeight(.semibold)
                .foregroundStyle(Theme.ok)
        } else if let latest {
            let when = ScheduleText.started(latest.start, now: .now, calendar: .current)
            switch latest.status {
            case .failed:
                Text("Failed · \(when)")
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.fail)
            case .stopped:
                Text("Stopped · \(when)")
                    .foregroundStyle(Theme.secondary)
            default:
                Text("\(when) · \(latest.duration.map { ScheduleText.duration($0) } ?? "–")")
                    .foregroundStyle(Theme.secondary)
            }
        } else {
            Text("Not run yet")
                .foregroundStyle(Theme.secondary)
        }
    }

    private func next(now: Date) -> String {
        if entry.job.isManual { return "Not scheduled" }
        if !entry.job.enabled { return "Paused" }
        if entry.job.run.isEmpty { return "Waiting for a script" }
        guard let next = model.engine.scheduler.nextRuns[entry.id] else {
            return entry.job.startTriggers.contains { $0.source != nil } ? "Waiting for success" : "Not scheduled"
        }
        let text = ScheduleText.next(next, now: now, calendar: .current)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
