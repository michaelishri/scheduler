import Foundation
import SchedulerControl
import SchedulerCore
import SchedulerMCP

public enum SettingsTab: String, CaseIterable, Sendable {
    case general = "General"
    case editor = "Editor"
    case mcp = "MCP"
}

/// The Settings page: the app's Settings window, as far as it applies in a terminal.
extension TUIApp {
    /// A line the keys can be on.
    private struct SettingsItem {
        var id: String
        var label: String
        var value: String
        /// What Return does here, for the bottom line.
        var verb: String
        /// Shown as "‹ value ›": Left and Right step through what it can be.
        var isChoice = false
    }

    private enum SettingsRow {
        case heading(String)
        case note(String, warning: Bool)
        case gap
        case item(SettingsItem)
        /// Something to read, not to change.
        case info(label: String, value: String, failed: Bool)
        /// A line of what a client is set up with, under the client's name.
        case code(String)
    }

    private func checkbox(_ on: Bool) -> String { on ? "[x] On" : "[ ] Off" }

    private var shownPort: Int {
        if case .listening(let port) = model.mcpStatus.state { port } else { settings.mcpPort }
    }

    private func masked(_ text: String, _ token: String) -> String {
        token.isEmpty ? text : text.replacingOccurrences(of: token, with: "••••••••" + token.suffix(4))
    }

    private var clientSetups: [ClientSetup] {
        ClientSetup.all(route: settingsRoute, commandPath: mcpCommandPath, port: shownPort, token: model.mcpToken)
    }

    private func settingsRows(width: Int) -> [SettingsRow] {
        func notes(_ text: String, warning: Bool = false) -> [SettingsRow] { wrap(text, width: width).map { .note($0, warning: warning) } }
        switch settingsTab {
        case .general:
            let who: String = switch model.keeper.phase {
            case .owner: "This terminal version"
            case .client(let owner): owner.kind == OwnerLock.app ? "The app" : "Another terminal version"
            default: "Nobody yet"
            }
            return [
                .info(label: "Jobs are run by", value: who, failed: false),
            ] + notes("Jobs run only while Scheduler is open: the app, or a terminal version. When the copy that runs them quits, another that is open carries on; with none open, the schedule stops.") + [
                .gap,
                .item(SettingsItem(id: "jobs", label: "Job files", value: Job.abbreviate(model.locations.jobs), verb: "show in Finder")),
                .item(SettingsItem(id: "runs", label: "Run history", value: Job.abbreviate(RunStore.root(support: model.locations.support)), verb: "show in Finder")),
            ]
        case .editor:
            let opens = externalEditor ?? "The system’s choice"
            return [
                .item(SettingsItem(id: "tab", label: "Tab width", value: "\(settings.editorTabWidth) spaces", verb: "change", isChoice: true)),
                .item(SettingsItem(id: "wrap", label: "Wrap long lines", value: checkbox(settings.editorWrapsLines), verb: "switch")),
                .item(SettingsItem(id: "numbers", label: "Line numbers", value: checkbox(settings.editorShowsLineNumbers), verb: "switch")),
            ] + notes("The size of the text and its colours are your terminal’s.") + [
                .gap,
                .info(label: "External editor", value: opens, failed: false),
            ] + notes("The program that opens scripts and job files when you choose to edit them outside Scheduler: $VISUAL, or else $EDITOR, as your shell has them set.")
        case .mcp:
            let status = model.mcpStatus
            let token = model.mcpToken
            let statusText: String, failed: Bool
            switch status.state {
            case .off: (statusText, failed) = ("Off", false)
            case .starting: (statusText, failed) = ("Starting…", false)
            case .listening(let port): (statusText, failed) = ("Listening on 127.0.0.1:\(port)", false)
            case .failed(let why): (statusText, failed) = (why, true)
            }
            var rows: [SettingsRow] = [
                .item(SettingsItem(id: "allow", label: "Allow agents to connect (MCP)", value: checkbox(settings.mcpEnabled), verb: "switch")),
                .info(label: "Status", value: statusText, failed: failed),
            ]
            if status.helperConnections > 0 {
                rows.append(.info(
                    label: "Through the command",
                    value: status.helperConnections == 1 ? "1 client connected" : "\(status.helperConnections) clients connected", failed: false
                ))
            }
            rows += notes("A connected agent can see, run, create, change and delete your jobs. A job runs a script, so that lets it run any command as you. Connect only agents you trust.")
            rows += [
                .gap, .heading("Over HTTP, on this Mac only"),
                .item(SettingsItem(id: "port", label: "Port", value: String(settings.mcpPort), verb: "change")),
                .item(SettingsItem(id: "address", label: "Address", value: MCPService.endpoint(port: shownPort), verb: "copy")),
            ]
            if token.isEmpty {
                rows.append(.info(label: "Token", value: "Made when MCP is first switched on", failed: false))
            } else {
                rows.append(.item(SettingsItem(id: "token", label: "Token", value: "••••••••" + token.suffix(4), verb: "copy")))
                rows.append(.item(SettingsItem(id: "newtoken", label: "", value: "New token…", verb: "make one")))
            }
            rows += [
                .gap, .heading("Connect a client"),
                .item(SettingsItem(
                    id: "route", label: "Clients connect by", value: settingsRoute == .command ? "Command" : "HTTP", verb: "change", isChoice: true
                )),
            ]
            for setup in clientSetups {
                rows.append(.item(SettingsItem(id: "client:\(setup.id)", label: setup.title, value: "", verb: "copy")))
                for line in masked(setup.text, token).split(separator: "\n", omittingEmptySubsequences: false) { rows.append(.code(String(line))) }
            }
            rows += notes(settingsRoute == .command
                ? "The command needs no token: only programs running as you can reach it. It opens Scheduler if it is not open."
                : "Each of these holds the token, which a client sends with every request. Over HTTP a client can connect only while Scheduler is open.")
            return rows
        }
    }

    private func items(_ rows: [SettingsRow]) -> [SettingsItem] {
        rows.compactMap { if case .item(let item) = $0 { item } else { nil } }
    }

    /// The rows as they are laid out now, for the keys.
    private var currentItems: [SettingsItem] { items(settingsRows(width: settingsWidth)) }
    private var settingsWidth: Int { min(max(frame.width - 4, 20), 92) }

    func drawSettings() {
        coverEverything()
        let page = frame.bounds.inset(bottom: 1)
        frame.fill(page, " ", style: palette.plain)
        let area = Rect(x: 2, y: 1, width: settingsWidth, height: page.height - 1)
        put("Settings", area.x, area.y, palette.title, in: area)
        // The pages, as the window's tabs.
        var x = area.x + 11
        for tab in SettingsTab.allCases {
            let picked = settingsTab == tab
            var style = picked ? Style(palette.onAccent, on: palette.accent, bold: true) : Style(palette.secondary)
            if colorless { style = picked ? Style(bold: true, inverse: true) : Style() }
            let start = x
            x = put(" \(tab.rawValue) ", x, area.y, style, in: area) + 1
            on(Rect(x: start, y: area.y, width: x - start - 1, height: 1), "settings-tab:\(tab.rawValue)") { [weak self] _ in self?.showSettings(tab) }
        }

        let rows = settingsRows(width: area.width)
        let items = items(rows)
        if !items.contains(where: { $0.id == settingsItem }) { settingsItem = items.first?.id ?? "" }
        let list = Rect(x: area.x, y: area.y + 2, width: area.width, height: area.height - 2)
        let labels = rows.compactMap { row -> Int? in
            switch row {
            case .item(let item): Cells.width(of: item.label)
            case .info(let label, _, _): Cells.width(of: label)
            default: nil
            }
        }
        // Values start in one column, after the longest label that leaves them room.
        let labelWidth = min((labels.filter { $0 <= 30 }.max() ?? 12) + 3, max(list.width / 2, 12))

        // Keep the line the keys are on in view; at either end of the list, show the page's end too.
        if let at = rows.firstIndex(where: { if case .item(let item) = $0 { item.id == settingsItem } else { false } }) {
            var last = at
            while last + 1 < rows.count, case .code = rows[last + 1] { last += 1 }
            if at < settingsTop { settingsTop = at }
            if last >= settingsTop + list.height { settingsTop = last - list.height + 1 }
            if items.first?.id == settingsItem { settingsTop = 0 }
            if items.last?.id == settingsItem { settingsTop = rows.count - list.height }
        }
        settingsTop = min(max(settingsTop, 0), max(rows.count - list.height, 0))

        for offset in 0..<list.height {
            let index = settingsTop + offset
            guard index < rows.count else { break }
            let y = list.y + offset
            let line = Rect(x: list.x, y: y, width: list.width, height: 1)
            switch rows[index] {
            case .gap:
                continue
            case .heading(let text):
                put(text, line.x, y, palette.title, in: line)
            case .note(let text, let warning):
                put(text, line.x, y, warning ? Style(palette.run) : palette.dim, in: line)
            case .code(let text):
                fitted(text, line.x + 2, y, width: line.width - 2, Style(palette.secondary), in: line)
            case .info(let label, let value, let failed):
                put(label, line.x, y, palette.dim, in: line)
                // A long reason (why MCP could not start) takes the rest of the line.
                fitted(value, line.x + labelWidth, y, width: line.width - labelWidth, failed ? Style(palette.fail) : palette.plain, in: line)
            case .item(let item):
                let here = item.id == settingsItem
                let valueX = Cells.width(of: item.label) + 3 > labelWidth ? line.x + Cells.width(of: item.label) + 3 : line.x + labelWidth
                put(item.label, line.x, y, here ? Style(palette.text, bold: true) : palette.plain, in: line)
                if item.id == "port", here, let field = settingsEdit {
                    let shown = field.window(width: 8)
                    frame.fill(Rect(x: valueX, y: y, width: 8, height: 1), " ", style: Style(palette.text, on: palette.band))
                    put(shown.text, valueX, y, Style(palette.text, on: palette.band), in: line)
                    frame.cursor = Point(valueX + shown.cursorCell, y)
                } else if item.id == "newtoken" {
                    button(item.value, id: "settings-button:\(item.id)", x: line.x + labelWidth - 1, y: y, chosen: here, in: line) { [weak self] in
                        self?.settingsItem = item.id
                        self?.actOnSetting(item.id)
                    }
                } else {
                    let text = item.isChoice ? "‹ \(item.value) ›" : item.value
                    fitted(text, valueX, y, width: line.maxX - valueX, item.id == "address" || item.id == "token" ? Style(palette.secondary) : palette.plain, in: line)
                }
                if here, item.id != "newtoken" || colorless { select(line, focused: true) }
                on(line, "settings:\(item.id)") { [weak self] mouse in
                    guard let self else { return }
                    if settingsItem != item.id { settingsEdit = nil }
                    settingsItem = item.id
                    // A click on either half of a choice steps it that way.
                    if item.isChoice {
                        stepSetting(item.id, by: mouse.at.x < valueX + (Cells.width(of: item.value) + 4) / 2 ? -1 : 1)
                    } else if settingsEdit == nil {
                        actOnSetting(item.id)
                    }
                }
            }
        }
        if rows.count > list.height {
            if settingsTop > 0 { put("↑", list.maxX, list.y, Style(palette.faint), in: page) }
            if settingsTop + list.height < rows.count { put("↓", list.maxX, list.maxY - 1, Style(palette.faint), in: page) }
        }
        onWheel(page) { [weak self] direction in
            guard let self else { return }
            settingsTop = min(max(settingsTop + direction * 3, 0), max(rows.count - list.height, 0))
        }
    }

    // MARK: Doing

    func openSettings() {
        stopEditing()
        showsSettings = true
        settingsEdit = nil
    }

    func closeSettings() {
        showsSettings = false
        settingsEdit = nil
    }

    private func showSettings(_ tab: SettingsTab) {
        guard settingsTab != tab else { return }
        settingsTab = tab
        settingsEdit = nil
        settingsItem = ""
        settingsTop = 0
    }

    func makeNewToken() {
        model.newMCPToken()
        flash("New token made")
    }

    private func stepSetting(_ id: String, by step: Int) {
        switch id {
        case "tab":
            let widths = AppSettings.tabWidths
            let at = widths.firstIndex(of: settings.editorTabWidth) ?? widths.firstIndex { $0 > settings.editorTabWidth } ?? 0
            let next = widths[min(max(at + step, 0), widths.count - 1)]
            if next != settings.editorTabWidth {
                settings.editorTabWidth = next
                model.shareSettings()
            }
        case "route":
            settingsRoute = step > 0 ? .http : .command
        default:
            break
        }
    }

    private func actOnSetting(_ id: String) {
        switch id {
        case "jobs":
            reveal(model.locations.jobs)
        case "runs":
            let root = RunStore.root(support: model.locations.support)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            reveal(root)
        case "tab":
            // Return goes round the choices.
            let widths = AppSettings.tabWidths
            settings.editorTabWidth = widths[((widths.firstIndex(of: settings.editorTabWidth) ?? 0) + 1) % widths.count]
            model.shareSettings()
        case "wrap":
            settings.editorWrapsLines.toggle()
            model.shareSettings()
        case "numbers":
            settings.editorShowsLineNumbers.toggle()
            model.shareSettings()
        case "allow":
            model.setMCPEnabled(!settings.mcpEnabled)
        case "port":
            settingsEdit = LineField(String(settings.mcpPort))
        case "address":
            copyText(MCPService.endpoint(port: shownPort))
            flash("Copied the address")
        case "token":
            copyText(model.mcpToken)
            flash("Copied the token")
        case "newtoken":
            localDialog = .newToken
        case "route":
            settingsRoute = settingsRoute == .command ? .http : .command
        default:
            guard id.hasPrefix("client:"), let setup = clientSetups.first(where: { "client:\($0.id)" == id }) else { return }
            copyText(setup.text)
            flash("Copied")
        }
    }

    /// Keeps the port that was typed, if it is one a program may listen on. False when it is not.
    private func commitPort() -> Bool {
        guard let field = settingsEdit else { return true }
        guard let number = Int(field.text.trimmingCharacters(in: .whitespaces)), (1024...65535).contains(number) else {
            flash("A port is a number from 1024 to 65535.")
            return false
        }
        settingsEdit = nil
        model.setMCPPort(number)
        return true
    }

    // MARK: Keys

    func settingsKey(_ press: KeyPress) {
        if settingsEdit != nil {
            switch (press.key, press.modifiers) {
            case (.enter, _): _ = commitPort()
            case (.escape, _): settingsEdit = nil
            case (.up, _), (.down, _), (.tab, _):
                if commitPort() { settingsKey(press) }
            case (.character("q"), .control), (.character("c"), .control): askToQuit()
            default:
                // Only what a port is made of.
                if let typed = press.typed, !typed.isNumber { return }
                _ = settingsEdit?.key(press)
            }
            return
        }
        let items = currentItems
        let at = items.firstIndex { $0.id == settingsItem } ?? 0
        let item = items.isEmpty ? nil : items[at]
        func move(to index: Int) {
            guard !items.isEmpty else { return }
            settingsItem = items[min(max(index, 0), items.count - 1)].id
        }
        func page(_ step: Int) {
            let tabs = SettingsTab.allCases
            showSettings(tabs[(tabs.firstIndex(of: settingsTab)! + step + tabs.count) % tabs.count])
        }
        switch (press.key, press.modifiers) {
        case (.escape, _), (.character(","), []), (.character("q"), []):
            closeSettings()
        case (.character("q"), .control), (.character("c"), .control):
            askToQuit()
        case (.character("?"), _), (.function(1), _):
            showsHelp = true
        case (.tab, let modifiers):
            page(modifiers.contains(.shift) ? -1 : 1)
        case (.character("1"), []), (.character("2"), []), (.character("3"), []):
            if case .character(let digit) = press.key, let number = digit.wholeNumberValue { showSettings(SettingsTab.allCases[number - 1]) }
        case (.up, _), (.character("k"), []): move(to: at - 1)
        case (.down, _), (.character("j"), []): move(to: at + 1)
        case (.home, _), (.pageUp, _): move(to: 0)
        case (.end, _), (.pageDown, _): move(to: items.count - 1)
        case (.left, _), (.character("h"), []):
            if let item, item.isChoice { stepSetting(item.id, by: -1) } else { page(-1) }
        case (.right, _), (.character("l"), []):
            if let item, item.isChoice { stepSetting(item.id, by: 1) } else { page(1) }
        case (.enter, _), (.character(" "), []):
            if let item { actOnSetting(item.id) }
        case (.character("r"), .control):
            model.refreshFromDisk()
        case (.character("l"), .control):
            onRedrawAll?()
        default:
            break
        }
    }

    func settingsPaste(_ text: String) {
        guard settingsEdit != nil else { return }
        settingsEdit?.insert(String(text.filter(\.isNumber)))
    }

    func settingsHints() -> [Hint] {
        if settingsEdit != nil { return [Hint("⏎", "keep"), Hint("Esc", "cancel")] }
        var hints = [Hint("↑↓", "move")]
        if let item = currentItems.first(where: { $0.id == settingsItem }) {
            if item.isChoice { hints.append(Hint("←→", "change")) } else { hints.append(Hint("⏎", item.verb)) }
        }
        return hints + [Hint("Tab", "next page"), Hint("Esc", "close"), Hint("?", "help")]
    }
}
