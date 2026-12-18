import Foundation
import SchedulerControl
import SchedulerCore

extension TUIApp {
    /// The main pane: the job or the group picked in the sidebar.
    func drawDetail(_ area: Rect) {
        guard let session = model.session else {
            put(model.connectionLine, area.x, area.y + 1, palette.dim, in: area)
            return
        }
        on(area, "detail") { [weak self] _ in self?.focus = .detail }
        if let entry = model.selectedEntry {
            drawJob(entry, session, area)
        } else if let group = model.selectedGroup {
            drawGroup(group, session, area)
        } else if session.entries.isEmpty, session.groups.isEmpty {
            let y = area.y + max(area.height / 2 - 3, 1)
            put("No jobs yet", area.x, y, palette.title, in: area)
            for (index, line) in wrap("Add a job to run a script at a set time, every few minutes, or only when you start it.", width: min(area.width, 60)).enumerated() {
                put(line, area.x, y + 2 + index, palette.dim, in: area)
            }
            button("New job", id: "empty:new", x: area.x, y: y + 5, kind: .primary, in: area) { [weak self] in self?.model.newJob() }
        } else {
            put("Pick a job or a group in the sidebar.", area.x, area.y + 1, palette.dim, in: area)
        }
    }

    /// Called when another job or group is shown.
    func detailSelectionChanged() {
        groupRow = 0
        groupTop = 0
        runsTop = 0
        outputTop = nil
        formItem = .name
        formTop = 0
        pickingDays = false
        rememberedSchedules = [:]
        stopEditing()
    }

    func show(tab: DetailTab) {
        guard model.tab != tab else { return }
        stopEditing()
        model.tab = tab
        outputTop = nil
        focus = .detail
    }

    // MARK: A job

    private func drawJob(_ entry: JobEntry, _ session: any SchedulerSession, _ area: Rect) {
        var y = area.y
        // The way back to the job's group: its name and the job's place in it.
        if let group = model.contextGroup {
            var crumb = group.name
            if let index = group.jobIDs.firstIndex(of: entry.id) { crumb += " · \(index + 1) of \(group.jobIDs.count)" }
            let end = fitted("▸ " + crumb, area.x, y, width: area.width, palette.dim, in: area)
            on(Rect(x: area.x, y: y, width: end - area.x, height: 1), "crumb") { [weak self] _ in self?.model.show(.group(group.id)) }
        }
        y += 1
        let running = session.isRunning(entry.id)
        let title = running ? "■ Stop" : "▶ Run now"
        let width = buttonWidth(title)
        button(title, id: "run", x: area.maxX - width, y: y, kind: running ? .danger : .primary, in: area) { [weak self] in
            if running { self?.model.stop(entry.id) } else { self?.model.runNow(entry.id) }
        }
        fitted(entry.job.name, area.x, y, width: area.width - width - 2, palette.title, in: area)
        y += 1
        fitted(entry.job.scriptURL.map { Job.abbreviate($0) } ?? "No script chosen", area.x, y, width: area.width, palette.dim, in: area)
        y += 2

        // The tabs, then when the job runs and when it runs next.
        var x = area.x
        // All four fit a pane of 40 cells; a narrower one gets a shorter word and loses the gaps.
        let roomy = area.width >= 40
        for tab in DetailTab.allCases {
            let picked = model.tab == tab
            let title = !roomy && tab == .configuration ? "Config" : tab.rawValue
            var style = picked ? Style(palette.text, on: palette.band, bold: true) : Style(palette.secondary)
            if colorless, picked { style = Style(bold: true, inverse: true) }
            if picked, focus == .detail, !colorless { style = Style(palette.onAccent, on: palette.accent, bold: true) }
            let start = x
            x = put(" \(title) ", x, y, style, in: area)
            on(Rect(x: start, y: y, width: x - start, height: 1).intersection(area), "tab:\(tab.rawValue)") { [weak self] _ in self?.show(tab: tab) }
            if roomy || area.width >= 33 { x += 1 }
        }
        y += 1
        let summary = ScheduleText.summary(entry.job.schedule)
        let next = nextRunLine(entry, session)
        let summaryEnd = fitted(summary, area.x, y, width: area.width, palette.title, in: area)
        putTrailing(next, right: area.maxX, y, width: area.maxX - summaryEnd - 2, palette.dim, in: area)
        y += 2

        if entry.error != nil {
            let detail = entry.hasValidSettings
                ? "Scheduler is still using the last valid settings: \(ScheduleText.summary(entry.job.schedule))."
                : "This job cannot run until the file is fixed."
            y = drawFileError(
                fileName: entry.fileName, problem: entry.error?.message ?? "", detail: detail, id: entry.id,
                canRestore: entry.hasValidSettings, file: model.fileURL(of: entry), y: y, area
            )
        }
        let content = Rect(x: area.x, y: y, width: area.width, height: area.maxY - y)
        guard content.height > 0 else { return }
        switch model.tab {
        case .runs: drawRuns(entry, session, content)
        case .output: drawOutputTab(entry, session, content)
        case .script: drawScript(entry, content)
        case .configuration: drawConfiguration(entry, content)
        }
    }

    private func nextRunLine(_ entry: JobEntry, _ session: any SchedulerSession) -> String {
        if entry.job.isManual { return "Runs only when started" }
        if !entry.job.enabled { return "Next run paused" }
        if entry.job.run.isEmpty { return "Waiting for a script" }
        guard let next = session.state.nextRuns[entry.id] else { return "Not scheduled" }
        return "Next run \(ScheduleText.next(next, now: now, calendar: calendar))"
    }

    /// What is wrong with a job's or a group's file, and the ways out. Returns the row after it.
    private func drawFileError(
        fileName: String, problem: String, detail: String, id: String, canRestore: Bool, file: URL, y: Int, _ area: Rect
    ) -> Int {
        var y = y
        put("! \(fileName) has an error", area.x, y, Style(palette.fail, bold: true), in: area)
        y += 1
        // Never more than a few lines: the page under it still has to show.
        for line in wrap("\(problem) \(detail)", width: area.width - 2).prefix(3) {
            put(line, area.x + 2, y, palette.plain, in: area)
            y += 1
        }
        var x = area.x + 2
        if canRestore {
            x = button("Restore last valid file", id: "restore", x: x, y: y, in: area) { [weak self] in self?.model.restoreLastValid(id) } + 1
        }
        button("Open in editor", id: "fix", x: x, y: y, in: area) { [weak self] in self?.openInEditor(file) }
        return y + 2
    }

    // MARK: A group

    private func drawGroup(_ group: GroupEntry, _ session: any SchedulerSession, _ area: Rect) {
        let entries = session.entries(in: group.id)
        let run = session.state.groupRuns[group.id]
        var y = area.y + 1
        var right = area.maxX
        if run != nil {
            let width = buttonWidth("■ Stop")
            button("■ Stop", id: "group:stop", x: right - width, y: y, kind: .danger, in: area) { [weak self] in self?.model.stopGroup(group.id) }
            right -= width + 1
        } else if group.hasValidSettings, !entries.isEmpty {
            // Two buttons where the app has one with an arrow: there is no menu to put the second in.
            let together = "Run all together", inOrder = "▶ Run all in order"
            if area.width >= buttonWidth(together) + buttonWidth(inOrder) + 14 {
                right -= buttonWidth(together)
                button(together, id: "group:together", x: right, y: y, in: area) { [weak self] in self?.model.runGroup(group.id, mode: .together) }
                right -= 1
            }
            right -= buttonWidth(inOrder)
            button(inOrder, id: "group:run", x: right, y: y, kind: .primary, in: area) { [weak self] in self?.model.runGroup(group.id) }
            right -= 1
        }
        fitted(group.name, area.x, y, width: right - area.x - 1, palette.title, in: area)
        y += 1
        fitted(Job.abbreviate(model.fileURL(of: group)), area.x, y, width: area.width, palette.dim, in: area)
        y += 2

        // How many jobs, what they did last, and what comes next.
        let band = Rect(x: area.x, y: y, width: area.width, height: 1)
        frame.fill(band, " ", style: colorless ? .plain : Style(palette.text, on: palette.band))
        let onBand: (Color, Bool) -> Style = { [palette, colorless] color, bold in
            colorless ? Style(bold: bold) : Style(color, on: palette.band, bold: bold)
        }
        let count = entries.isEmpty ? "No jobs" : entries.count == 1 ? "1 job" : "\(entries.count) jobs"
        var x = put(count, band.x + 1, y, onBand(palette.text, true), in: band) + 3
        if let note = groupNote(entries, run, session) {
            x = put((note.dot ? "● " : "") + note.text, x, y, onBand(note.color, true), in: band) + 2
        }
        let ending = groupEnding(entries, run, session)
        let room = band.maxX - 1 - x
        if let text = [ending.full, ending.short].first(where: { Cells.width(of: $0) <= room }) {
            putTrailing(text, right: band.maxX - 1, y, width: room, onBand(palette.secondary, false), in: band)
        }
        y += 2

        if group.error != nil {
            let detail = group.hasValidSettings
                ? "Scheduler is still using the last valid version of this group."
                : "The group cannot be used until the file is fixed."
            y = drawFileError(
                fileName: group.fileName, problem: group.error?.message ?? "", detail: detail, id: group.id,
                canRestore: group.hasValidSettings, file: model.fileURL(of: group), y: y, area
            )
        }

        put("Jobs", area.x, y, palette.title, in: area)
        if entries.count > 1 {
            putTrailing("K and J change the order.", right: area.maxX, y, width: area.width - 6, palette.dim, in: area)
        }
        y += 1
        guard !entries.isEmpty else {
            put(group.hasValidSettings ? "No jobs in this group yet." : "The jobs cannot be shown until the file is fixed.", area.x, y + 1, palette.dim, in: area)
            if group.hasValidSettings {
                button("New job", id: "group:new", x: area.x, y: y + 3, in: area) { [weak self] in self?.model.newJob(in: group.id) }
            }
            return
        }
        drawGroupTable(group, entries, run, session, Rect(x: area.x, y: y, width: area.width, height: area.maxY - y))
    }

    private func groupNote(_ entries: [JobEntry], _ run: GroupRun?, _ session: any SchedulerSession) -> (text: String, color: Color, dot: Bool)? {
        if let run, run.mode == .together {
            return ("Running together · \(run.pending.count) of \(run.runIDs.count) still running", palette.run, true)
        }
        if let run {
            return ("Running in order · job \(min(run.index + 1, run.jobIDs.count)) of \(run.jobIDs.count)", palette.run, true)
        }
        let running = entries.filter { session.isRunning($0.id) }.count
        if running > 0 { return ("\(running) running", palette.run, false) }
        let latest = entries.map { session.latest($0.id)?.status }
        let failed = latest.filter { $0 == .failed }.count
        if failed > 0 { return ("\(failed) failed last time", palette.fail, false) }
        if !entries.isEmpty, latest.allSatisfy({ $0 == .succeeded }) { return ("All succeeded last time", palette.ok, false) }
        return nil
    }

    /// What the far end of the band says, in full and in fewer words.
    private func groupEnding(_ entries: [JobEntry], _ run: GroupRun?, _ session: any SchedulerSession) -> (full: String, short: String) {
        if let run {
            let started = "Started \(ScheduleText.lastRan(run.started, now: now, calendar: calendar))"
            return ("\(started) by \(run.byAgent ? "an agent" : "hand")", started)
        }
        let next = entries
            .compactMap { entry in session.state.nextRuns[entry.id].map { (entry, $0) } }
            .min { $0.1 < $1.1 }
        guard let next else { return ("No scheduled runs", "No scheduled runs") }
        let when = ScheduleText.next(next.1, now: now, calendar: calendar)
        return ("Next: \(next.0.job.name), \(when)", "Next: \(when)")
    }

    /// The group's jobs in their order: what each did last and when it runs next.
    private func drawGroupTable(_ group: GroupEntry, _ entries: [JobEntry], _ run: GroupRun?, _ session: any SchedulerSession, _ area: Rect) {
        let focused = focus == .detail
        groupRow = min(max(groupRow, 0), entries.count - 1)
        // Columns: number, dot, the job, what it did last, when it runs next, and a button to run it.
        let showsNext = area.width >= 74
        let nextWidth = showsNext ? 20 : 0
        let lastWidth = min(26, max(area.width - 6 - 14 - nextWidth - 4, 12))
        let nameX = area.x + 6
        let lastX = area.maxX - 4 - nextWidth - lastWidth
        let nextX = area.maxX - 4 - nextWidth
        let nameWidth = lastX - nameX - 1

        let heading = Rect(x: area.x, y: area.y, width: area.width, height: 1)
        let headStyle = colorless ? Style(bold: true) : Style(palette.secondary, on: palette.band, bold: true)
        frame.fill(heading, " ", style: headStyle)
        put("Job", nameX, heading.y, headStyle, in: heading)
        put("Last run", lastX, heading.y, headStyle, in: heading)
        if showsNext { put("Next run", nextX, heading.y, headStyle, in: heading) }

        // The note under the table gives way before the rows do.
        let note = wrap(
            "Run all in order (R) starts these one after another, top to bottom, and stops at the first failure. "
                + "Run all together (T) starts them all at once. A job with its own schedule still runs on it.",
            width: area.width
        )
        let listTop = area.y + 1
        var listHeight = area.maxY - listTop
        let showsNote = listHeight >= entries.count * 2 + 1 + note.count
        if showsNote { listHeight = entries.count * 2 }
        let visible = max(listHeight / 2, 1)
        if groupRow < groupTop { groupTop = groupRow }
        if groupRow >= groupTop + visible { groupTop = groupRow - visible + 1 }
        groupTop = min(max(groupTop, 0), max(entries.count - visible, 0))

        for offset in 0..<visible {
            let index = groupTop + offset
            guard index < entries.count else { break }
            let entry = entries[index], y = listTop + offset * 2
            let rect = Rect(x: area.x, y: y, width: area.width, height: 2).intersection(area)
            let running = session.isRunning(entry.id)
            let status = session.status(of: entry.id)
            putTrailing("\(index + 1)", right: area.x + 3, y, width: 3, palette.dim, in: rect)
            put("●", area.x + 4, y, Style(palette.color(of: status)), in: rect)
            fitted(entry.job.name, nameX, y, width: nameWidth, palette.title, in: rect)
            fitted(entry.job.run.isEmpty ? "No script chosen" : ScheduleText.summary(entry.job.schedule), nameX, y + 1, width: nameWidth, palette.dim, in: rect)
            let last = groupLastRun(entry, run, running: running, session)
            fitted(last.text, lastX, y, width: lastWidth, Style(last.color, bold: last.bold), in: rect)
            if showsNext { fitted(groupNextRun(entry, session), nextX, y, width: nextWidth, palette.dim, in: rect) }
            if index == groupRow { select(rect, focused: focused) }
            on(rect, "group:row:\(index)") { [weak self] _ in
                guard let self else { return }
                focus = .detail
                // A second click on the row that is already picked opens the job.
                if groupRow == index, clickCount >= 2 { model.show(.job(entry.id)) }
                groupRow = index
            }
            button(running ? "■" : "▶", id: "group:run:\(index)", x: area.maxX - 3, y: y, kind: running ? .danger : .plain, in: rect) { [weak self] in
                if running { self?.model.stop(entry.id) } else { self?.model.runNow(entry.id) }
            }
        }
        onWheel(area) { [weak self] direction in
            guard let self else { return }
            groupRow = min(max(groupRow + direction, 0), entries.count - 1)
        }
        if showsNote {
            for (index, line) in note.enumerated() {
                put(line, area.x, listTop + listHeight + 1 + index, palette.dim, in: area)
            }
        }
    }

    /// "Today 01:30 · 41.0s", "Failed · Today 03:00", and during a run in order "Done · 52.0s", "Running · 18s" or "Waiting".
    private func groupLastRun(_ entry: JobEntry, _ run: GroupRun?, running: Bool, _ session: any SchedulerSession) -> (text: String, color: Color, bold: Bool) {
        let latest = session.latest(entry.id)
        let step = run?.step(of: entry.id)
        let stepRun = run?.runIDs[entry.id].flatMap { session.run($0, job: entry.id) }
        if running, let latest {
            return ("Running · \(ScheduleText.running(now.timeIntervalSince(latest.start)))", palette.run, true)
        }
        if step == .waiting || (step == .current && stepRun == nil) { return ("Waiting", palette.secondary, false) }
        if step == .done, let stepRun, stepRun.status == .succeeded {
            return ("Done · \(stepRun.duration.map { ScheduleText.duration($0) } ?? "–")", palette.ok, true)
        }
        guard let latest else { return ("Not run yet", palette.secondary, false) }
        let when = ScheduleText.started(latest.start, now: now, calendar: calendar)
        switch latest.status {
        case .failed: return ("Failed · \(when)", palette.fail, true)
        case .stopped: return ("Stopped · \(when)", palette.secondary, false)
        default: return ("\(when) · \(latest.duration.map { ScheduleText.duration($0) } ?? "–")", palette.secondary, false)
        }
    }

    private func groupNextRun(_ entry: JobEntry, _ session: any SchedulerSession) -> String {
        if entry.job.isManual { return "Not scheduled" }
        if !entry.job.enabled { return "Paused" }
        if entry.job.run.isEmpty { return "Waiting for a script" }
        guard let next = session.state.nextRuns[entry.id] else { return "Not scheduled" }
        let text = ScheduleText.next(next, now: now, calendar: calendar)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The job the keys act on: the one shown, or the row picked on a group's page.
    var targetEntry: JobEntry? {
        if let entry = model.selectedEntry { return entry }
        guard focus == .detail, let group = model.selectedGroup, let session = model.session else { return nil }
        let entries = session.entries(in: group.id)
        return entries.indices.contains(groupRow) ? entries[groupRow] : nil
    }

    /// The keys of the main pane. False for a key it has no use for.
    func detailKey(_ press: KeyPress) -> Bool {
        if let group = model.selectedGroup, let session = model.session {
            let count = session.entries(in: group.id).count
            switch (press.key, press.modifiers) {
            case (.up, []), (.character("k"), []): groupRow = max(groupRow - 1, 0)
            case (.down, []), (.character("j"), []): groupRow = min(groupRow + 1, max(count - 1, 0))
            case (.home, _): groupRow = 0
            case (.end, _): groupRow = max(count - 1, 0)
            case (.enter, _), (.right, []):
                targetEntry.map { model.show(.job($0.id)) }
            case (.left, []), (.escape, _):
                focus = .sidebar
            default: return false
            }
            return true
        }
        guard let entry = model.selectedEntry else {
            if press.key == .left || press.key == .escape {
                focus = .sidebar
                return true
            }
            return false
        }
        switch (press.key, press.modifiers) {
        case (.left, [.alt]), (.escape, _):
            focus = .sidebar
            return true
        case (.left, []) where model.tab == .runs || model.tab == .output:
            focus = .sidebar
            return true
        case (.character("s"), .control) where model.tab != .script:
            // Saves the script from any tab, as the app's menu does.
            saveScript()
            return true
        default:
            break
        }
        switch model.tab {
        case .runs: return runsKey(press, entry)
        case .output: return outputKey(press, entry)
        case .script: return scriptKey(press, entry)
        case .configuration: return configurationKey(press, entry)
        }
    }

    func detailHints() -> [Hint] {
        if model.selectedGroup != nil {
            return [Hint("↑↓", "pick"), Hint("⏎", "open"), Hint("R", "run all"), Hint("T", "together")]
        }
        guard model.selectedEntry != nil else { return [] }
        switch model.tab {
        case .runs: return [Hint("↑↓", "pick a run"), Hint("⏎", "larger")]
        case .output: return [Hint("↑↓", "scroll"), Hint("[ ]", "runs"), Hint("f", "follow"), Hint("y", "copy")]
        case .script: return scriptHints()
        case .configuration: return [Hint("↑↓", "field"), Hint("⏎", "change")]
        }
    }
}
