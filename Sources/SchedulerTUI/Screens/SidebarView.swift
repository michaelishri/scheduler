import Foundation
import SchedulerControl
import SchedulerCore

extension TUIApp {
    /// One line of the sidebar's list: which row it belongs to and which of the row's lines it is.
    private struct Line {
        var row: Int
        /// 0 and 1 for a row's own lines, -1 for the gap above a heading.
        var part: Int
    }

    private func lines(of rows: [SidebarRow]) -> [Line] {
        var lines: [Line] = []
        for (index, row) in rows.enumerated() {
            switch row {
            case .heading:
                if index > 0 { lines.append(Line(row: index, part: -1)) }
                lines.append(Line(row: index, part: 0))
            case .group:
                lines.append(Line(row: index, part: 0))
            case .job:
                lines.append(Line(row: index, part: 0))
                lines.append(Line(row: index, part: 1))
            }
        }
        return lines
    }

    func drawSidebar(_ area: Rect) {
        let focused = focus == .sidebar
        // "Groups | Activity", with a count of what is running beside Activity.
        var x = area.x + 1
        for mode in SidebarMode.allCases {
            let picked = model.sidebar == mode
            var style = picked ? Style(palette.text, on: palette.band, bold: true) : Style(palette.secondary)
            if colorless, picked { style = Style(bold: true, inverse: true) }
            let start = x
            x = put(" \(mode.rawValue) ", x, area.y, style, in: area)
            if mode == .activity, model.runningCount > 0 {
                x = put("● \(model.runningCount) ", x, area.y, style.with { $0.foreground = palette.run }, in: area)
            }
            on(Rect(x: start, y: area.y, width: x - start, height: 1).intersection(area), "mode:\(mode.rawValue)") { [weak self] _ in
                self?.model.sidebar = mode
                self?.sidebarFollowsSelection = true
                self?.focus = .sidebar
            }
            x += 1
        }

        let list = area.inset(top: 2)
        let rows = model.sidebarRows(now: now)
        guard !rows.isEmpty else {
            put("No jobs yet.", list.x + 1, list.y, palette.dim, in: list)
            return
        }
        if !rows.contains(where: { $0.target != nil }) {
            put("No jobs yet.", list.x + 1, list.y + 2, palette.dim, in: list)
        }
        let lines = lines(of: rows)
        // Keep the selection in view when it was moved, and the list filled when it got shorter.
        if sidebarFollowsSelection, let shown = model.shown,
           let first = lines.firstIndex(where: { rows[$0.row].target == shown }),
           let last = lines.lastIndex(where: { rows[$0.row].target == shown }) {
            if first < sidebarTop { sidebarTop = first }
            if last >= sidebarTop + list.height { sidebarTop = last - list.height + 1 }
            // A heading just above stays in view with the first row under it.
            if sidebarTop > 0, sidebarTop <= 2, first - sidebarTop < list.height - 2 { sidebarTop = 0 }
            sidebarFollowsSelection = false
        }
        sidebarTop = min(max(sidebarTop, 0), max(lines.count - list.height, 0))

        for offset in 0..<list.height {
            let index = sidebarTop + offset
            guard index < lines.count else { break }
            let line = lines[index], y = list.y + offset
            guard line.part >= 0 else { continue }
            let rect = Rect(x: list.x, y: y, width: list.width, height: 1)
            let row = rows[line.row]
            switch row {
            case .heading(let title):
                put(title, list.x + 1, y, Style(palette.secondary, bold: true), in: rect)
                if line.row == 0, model.sidebar == .groups {
                    put("+", list.maxX - 2, y, Style(palette.accentText, bold: true), in: rect)
                    on(Rect(x: list.maxX - 3, y: y, width: 3, height: 1), "new") { [weak self] _ in self?.model.newJob(in: self?.model.contextGroup?.id) }
                }
                continue
            case .group(let group, let running, let failed, let expanded):
                drawGroupRow(group, running: running, failed: failed, expanded: expanded, rect)
            case .job(let entry, let status, let detail, let indented):
                drawJobRow(entry, status: status, detail: detail, indented: indented, part: line.part, rect)
            }
            if let target = row.target {
                if target == model.shown { select(rect, focused: focused) }
                on(rect, "side:\(index)") { [weak self] mouse in
                    guard let self else { return }
                    focus = .sidebar
                    // The arrow folds and unfolds; the rest of the row shows the group.
                    if case .group(let group, _, _, _) = row, mouse.at.x <= rect.x + 2 {
                        model.toggleExpanded(group.id)
                    } else {
                        model.show(target)
                    }
                }
            }
        }
        onWheel(area) { [weak self] direction in self?.sidebarTop += direction * 2 }
        // More above or below than fits: say so at the edge.
        if sidebarTop > 0 { put("↑", list.maxX - 1, list.y, palette.dim, in: list) }
        if sidebarTop + list.height < lines.count { put("↓", list.maxX - 1, list.maxY - 1, palette.dim, in: list) }
    }

    private func drawGroupRow(_ group: GroupEntry, running: Int, failed: Int, expanded: Bool, _ rect: Rect) {
        put(expanded ? "▾" : "▸", rect.x + 1, rect.y, palette.dim, in: rect)
        // Folded shut, a group says what is inside: what is running, what failed, or how many jobs.
        var badge = "", color = palette.secondary
        if group.error != nil {
            (badge, color) = ("File error", palette.fail)
        } else if !expanded {
            if running > 0 {
                (badge, color) = ("● \(running)", palette.run)
            } else if failed > 0 {
                (badge, color) = ("● \(failed)", palette.fail)
            } else {
                badge = "\(group.jobIDs.count)"
            }
        }
        let badgeWidth = badge.isEmpty ? 0 : Cells.width(of: badge) + 1
        fitted(group.name, rect.x + 3, rect.y, width: rect.width - 4 - badgeWidth, palette.title, in: rect)
        if !badge.isEmpty { putTrailing(badge, right: rect.maxX - 1, rect.y, width: rect.width - 4, Style(color, bold: true), in: rect) }
    }

    private func drawJobRow(_ entry: JobEntry, status: JobStatus, detail: String, indented: Bool, part: Int, _ rect: Rect) {
        let x = rect.x + (indented ? 3 : 1)
        if part == 0 {
            put("●", x, rect.y, Style(palette.color(of: status)), in: rect)
            let badge = status.badge
            let badgeWidth = badge.isEmpty ? 0 : Cells.width(of: badge) + 1
            fitted(entry.job.name, x + 2, rect.y, width: rect.maxX - 1 - (x + 2) - badgeWidth, palette.title, in: rect)
            if !badge.isEmpty {
                putTrailing(badge, right: rect.maxX - 1, rect.y, width: rect.width - 4, Style(palette.color(of: status), bold: status == .running || status == .failed), in: rect)
            }
        } else {
            fitted(detail, x + 2, rect.y, width: rect.maxX - 1 - (x + 2), palette.dim, in: rect)
        }
    }

    /// The keys of the sidebar. False for a key it has no use for.
    func sidebarKey(_ press: KeyPress) -> Bool {
        let rows = model.sidebarRows(now: now)
        let targets = rows.compactMap(\.target)
        switch (press.key, press.modifiers) {
        case (.up, []), (.character("k"), []):
            model.step(down: false)
        case (.down, []), (.character("j"), []):
            model.step(down: true)
        case (.home, _):
            targets.first.map { model.show($0) }
        case (.end, _):
            targets.last.map { model.show($0) }
        case (.pageUp, _), (.pageDown, _):
            guard let shown = model.shown, let index = targets.firstIndex(of: shown) else { return true }
            let step = max((frame.height - 4) / 2, 1) * (press.key == .pageUp ? -1 : 1)
            model.show(targets[min(max(index + step, 0), targets.count - 1)])
        case (.left, []), (.character("h"), []):
            switch model.shown {
            case .group(let id) where model.isExpanded(id): model.toggleExpanded(id)
            case .job(let id) where model.sidebar == .groups:
                if let group = Job.groupID(of: id) { model.show(.group(group)) }
            default: break
            }
        case (.right, []), (.character("l"), []):
            if case .group(let id) = model.shown, !model.isExpanded(id), model.sidebar == .groups {
                model.toggleExpanded(id)
            } else {
                focus = .detail
            }
        case (.enter, _):
            focus = .detail
        case (.character(" "), []):
            // A group folds; a job is paused or resumed by the same key everywhere.
            guard case .group(let id) = model.shown, model.sidebar == .groups else { return false }
            model.toggleExpanded(id)
        default:
            return false
        }
        sidebarFollowsSelection = true
        return true
    }
}
