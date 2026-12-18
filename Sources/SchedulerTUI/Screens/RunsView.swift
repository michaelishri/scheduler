import Foundation
import SchedulerControl
import SchedulerCore

/// Reads one run's output as it is written and keeps it as lines that are safe to draw: the
/// command first, then what the script printed, then how it ended.
@MainActor
final class OutputReader {
    private(set) var lines = LogLines()
    private var tail: LogTail?
    private var key: String?
    private var ended = false
    /// Called when more output arrived.
    var onAppend: (() -> Void)?

    /// What the script printed, as it was written.
    var raw: String { tail?.text ?? "" }

    /// Makes this the reader of one run. Calling it again for the same run only looks for how it ended.
    func read(_ run: RunRecord, command: String, url: URL) {
        let key = run.jobID + "/" + run.id
        if key != self.key {
            tail?.stop()
            self.key = key
            ended = false
            lines = LogLines()
            lines.append("$ \(command)\n")
            let tail = LogTail(url: url)
            tail.onAppend = { [weak self] piece in
                guard let self, self.key == key else { return }
                lines.append(piece)
                onAppend?()
            }
            self.tail = tail
            tail.start()
            tail.readNow()
        }
        guard run.status != .running, !ended else { return }
        ended = true
        tail?.finish()
        guard let footer = run.footer else { return }
        // The last words of the script and how it ended do not share a line.
        if lines.lines.last?.isEmpty == false { lines.append("\n") }
        lines.append(footer)
    }

    func close() {
        tail?.stop()
        tail = nil
        key = nil
        lines = LogLines()
    }
}

extension TUIApp {
    /// "Today 14:30 · Schedule", and the time taken when asked for.
    private func meta(_ run: RunRecord, withDuration: Bool) -> String {
        var text = "\(ScheduleText.started(run.start, now: now, calendar: calendar)) · \(run.triggerText)"
        guard withDuration else { return text }
        if run.status == .running {
            text += " · \(ScheduleText.elapsed(now.timeIntervalSince(run.start)))"
        } else if let duration = run.duration {
            text += " · \(ScheduleText.duration(duration))"
        }
        return text
    }

    // MARK: The Runs tab

    func drawRuns(_ entry: JobEntry, _ session: any SchedulerSession, _ area: Rect) {
        let runs = model.runs(of: entry.id)
        let shown = model.shownRun(of: entry.id)
        let focused = focus == .detail
        var y = area.y
        put("Runs", area.x, y, palette.title, in: area)
        if !runs.isEmpty { putTrailing("Pick a run to read its output.", right: area.maxX, y, width: area.width - 6, palette.dim, in: area) }
        y += 1

        // Started, Trigger, Duration, Result: the app's shares of the width, with room for the longest words.
        let trigger = max(10, area.width * 20 / 100), duration = max(9, area.width * 16 / 100), result = max(10, area.width * 20 / 100)
        let started = max(area.width - trigger - duration - result, 8)
        let columns = [area.x + 1, area.x + started, area.x + started + trigger, area.x + started + trigger + duration]
        let heading = Rect(x: area.x, y: y, width: area.width, height: 1)
        let headStyle = colorless ? Style(bold: true) : Style(palette.secondary, on: palette.band, bold: true)
        frame.fill(heading, " ", style: headStyle)
        for (title, x) in zip(["Started", "Trigger", "Duration", "Result"], columns) { put(title, x, y, headStyle, in: heading) }
        y += 1

        // Five runs show at once; older ones scroll. A short window shows fewer, down to two.
        let room = area.maxY - y - 2
        let visible = max(min(runs.count, 5, room - 3), min(runs.count, 2), 1)
        if let shown, let index = runs.firstIndex(where: { $0.id == shown.id }) {
            if index < runsTop { runsTop = index }
            if index >= runsTop + visible { runsTop = index - visible + 1 }
        }
        runsTop = min(max(runsTop, 0), max(runs.count - visible, 0))
        if runs.isEmpty {
            put("No runs yet", columns[0], y, palette.dim, in: area)
        }
        for offset in 0..<visible {
            let index = runsTop + offset
            guard index < runs.count else { break }
            let run = runs[index]
            let rect = Rect(x: area.x, y: y + offset, width: area.width, height: 1).intersection(area)
            fitted(ScheduleText.started(run.start, now: now, calendar: calendar), columns[0], rect.y, width: started - 1, palette.plain, in: rect)
            fitted(run.triggerText, columns[1], rect.y, width: trigger - 1, palette.dim, in: rect)
            let took = run.status == .running
                ? ScheduleText.elapsed(now.timeIntervalSince(run.start))
                : run.duration.map { ScheduleText.duration($0) } ?? "–"
            fitted(took, columns[2], rect.y, width: duration - 1, palette.dim, in: rect)
            fitted(run.status.label, columns[3], rect.y, width: result - 1, Style(palette.color(of: run.status), bold: true), in: rect)
            if run.id == shown?.id { select(rect, focused: focused) }
            on(rect, "run:\(index)") { [weak self] _ in
                guard let self else { return }
                focus = .detail
                // A second click on the run that is already picked opens it at full size.
                if run.id == shown?.id, clickCount >= 2 { show(tab: .output) }
                model.pick(run: run.id, of: entry.id)
                outputTop = nil
            }
        }
        if runs.count > visible {
            if runsTop > 0 { put("↑", area.maxX - 1, y, palette.dim, in: area) }
            if runsTop + visible < runs.count { put("↓", area.maxX - 1, y + visible - 1, palette.dim, in: area) }
        }
        onWheel(Rect(x: area.x, y: y, width: area.width, height: visible)) { [weak self] direction in
            self?.stepRun(entry.id, older: direction > 0)
        }
        y += max(visible, 1) + 1

        drawOutputHeading(entry, shown, y: y, area, full: false)
        drawOutputPanel(entry, shown, Rect(x: area.x, y: y + 1, width: area.width, height: area.maxY - y - 1))
    }

    func stepRun(_ jobID: String, older: Bool) {
        guard model.canStep(jobID, older: older) else { return }
        model.step(jobID, older: older)
        outputTop = nil
    }

    /// "Output ● Live", the Follow switch, and which run this is.
    private func drawOutputHeading(_ entry: JobEntry, _ run: RunRecord?, y: Int, _ area: Rect, full: Bool) {
        var x = put("Output", area.x, y, palette.title, in: area) + 1
        if run?.status == .running { x = put("● Live", x, y, Style(palette.run, bold: true), in: area) + 1 }
        guard let run else { return }
        if full {
            // On the Output tab: the way to the runs before and after this one.
            for (title, older) in [("‹", true), ("›", false)] {
                let can = model.canStep(entry.id, older: older)
                let start = x + 1
                x = put(" \(title) ", start, y, can ? Style(palette.text, on: palette.band, bold: true) : Style(palette.faint), in: area)
                if can { on(Rect(x: start, y: y, width: 3, height: 1), "step:\(title)") { [weak self] _ in self?.stepRun(entry.id, older: older) } }
            }
            x += 1
        }
        // From the far end: which run, then the switch. The run gives way first when the pane is narrow.
        var right = area.maxX
        let which = meta(run, withDuration: true)
        let follow = (model.follow ? "[x]" : "[ ]") + " Follow output"
        if right - x >= Cells.width(of: which) + Cells.width(of: follow) + 3 {
            putTrailing(which, right: right, y, width: Cells.width(of: which), palette.dim, in: area)
            right -= Cells.width(of: which) + 2
        }
        guard right - x >= Cells.width(of: follow) else { return }
        let start = right - Cells.width(of: follow)
        put(follow, start, y, palette.plain, in: area)
        on(Rect(x: start, y: y, width: Cells.width(of: follow), height: 1), "follow") { [weak self] _ in self?.toggleFollow() }
    }

    func toggleFollow() {
        model.follow.toggle()
        outputTop = nil
    }

    // MARK: The output

    /// The panel that shows a run: the command, what it printed and how it ended.
    private func drawOutputPanel(_ entry: JobEntry, _ run: RunRecord?, _ rect: Rect) {
        guard !rect.isEmpty else { return }
        let style = colorless ? Style.plain : Style(palette.panelText, on: palette.panel)
        frame.fill(rect, " ", style: style)
        let inner = rect.inset(left: 1, right: 2)
        outputSize = (inner.width, inner.height)
        guard let run else {
            output.close()
            put(Cells.fit("No runs yet. Press r to try this job.", inner.width), inner.x, inner.y, style, in: inner)
            return
        }
        output.onAppend = { [weak self] in self?.onNeedsDisplay?() }
        output.read(run, command: entry.job.scriptURL.map { Job.abbreviate($0) } ?? entry.job.run, url: model.logURL(of: run))
        let lines = output.lines
        let end = lines.end(width: inner.width, height: inner.height)
        // Following keeps the newest output in view; otherwise the view stays where it was put.
        var top = model.follow ? end : outputTop ?? LogLines.Place()
        if top.line > end.line || (top.line == end.line && top.row > end.row) { top = end }
        for (offset, row) in lines.visible(from: top, width: inner.width, height: inner.height).enumerated() {
            put(row, inner.x, inner.y + offset, style, in: inner)
        }
        // More than fits: a mark at the edge shows how far through the view is.
        if end != LogLines.Place(), rect.height > 1 {
            let progress = lines.progress(of: top, width: inner.width, height: inner.height)
            let at = rect.y + Int((progress * Double(rect.height - 1)).rounded())
            put("▐", rect.maxX - 1, at, colorless ? .plain : Style(palette.faint, on: palette.panel), in: rect)
        }
        onWheel(rect) { [weak self] direction in self?.scrollOutput(by: direction * 3) }
        on(rect, "output") { [weak self] _ in self?.focus = .detail }
    }

    /// Moves the output up (negative) or down by rows. Scrolling up stops following.
    func scrollOutput(by rows: Int) {
        let lines = output.lines
        let end = lines.end(width: outputSize.width, height: outputSize.height)
        let current = model.follow ? end : outputTop ?? LogLines.Place()
        if rows < 0, model.follow { model.follow = false }
        outputTop = lines.move(current, by: rows, width: outputSize.width, height: outputSize.height)
    }

    // MARK: The Output tab

    func drawOutputTab(_ entry: JobEntry, _ session: any SchedulerSession, _ area: Rect) {
        let run = model.shownRun(of: entry.id)
        drawOutputHeading(entry, run, y: area.y, area, full: true)
        drawOutputPanel(entry, run, Rect(x: area.x, y: area.y + 1, width: area.width, height: area.height - 1))
    }

    func runsKey(_ press: KeyPress, _ entry: JobEntry) -> Bool {
        switch (press.key, press.modifiers) {
        case (.up, []), (.character("k"), []): stepRun(entry.id, older: false)
        case (.down, []), (.character("j"), []): stepRun(entry.id, older: true)
        case (.enter, _), (.right, []): show(tab: .output)
        case (.pageUp, _): scrollOutput(by: -max(outputSize.height - 1, 1))
        case (.pageDown, _): scrollOutput(by: max(outputSize.height - 1, 1))
        default: return false
        }
        return true
    }

    func outputKey(_ press: KeyPress, _ entry: JobEntry) -> Bool {
        let page = max(outputSize.height - 1, 1)
        switch (press.key, press.modifiers) {
        case (.up, []), (.character("k"), []): scrollOutput(by: -1)
        case (.down, []), (.character("j"), []): scrollOutput(by: 1)
        case (.pageUp, _), (.character("b"), .control): scrollOutput(by: -page)
        case (.pageDown, _), (.character(" "), []): scrollOutput(by: page)
        case (.home, _):
            if model.follow { model.follow = false }
            outputTop = LogLines.Place()
        case (.end, _):
            outputTop = output.lines.end(width: outputSize.width, height: outputSize.height)
        default: return false
        }
        return true
    }

    /// Copies what the shown run printed.
    func copyOutput() {
        guard let entry = model.selectedEntry, model.shownRun(of: entry.id) != nil, model.tab == .runs || model.tab == .output else { return }
        copyText(output.raw)
        flash("Output copied")
    }
}
