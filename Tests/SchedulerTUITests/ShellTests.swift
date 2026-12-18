import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// Where the frames are written when asked for, to be read beside the app's pictures.
let framesFolder = ProcessInfo.processInfo.environment["SCHEDULER_TUI_FRAMES"]

func save(_ frame: Frame, _ name: String) {
    guard let framesFolder else { return }
    try? FileManager.default.createDirectory(atPath: framesFolder, withIntermediateDirectories: true)
    try? frame.text.write(toFile: "\(framesFolder)/\(name).txt", atomically: true, encoding: .utf8)
}

/// The sidebar's part of a frame, as one text.
@MainActor
func sidebar(_ frame: Frame) -> String {
    let edge = frame.find("│")?.x ?? 30
    return frame.text(in: Rect(x: 0, y: 0, width: edge, height: frame.height - 1)).joined(separator: "\n")
}

@MainActor
@Suite(.serialized) struct ShellTests {
    @Test func theWindowInCells() async throws {
        let folder = Folder()
        folder.sample()
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        app.model.show(.job("certificates/renew-certificates"))
        let frame = app.render(width: 100, height: 30)
        save(frame, "01-job-100x30")
        let lines = frame.lines
        // The sidebar: the two ways to list, the heading, groups with their jobs, then jobs on their own.
        #expect(lines[0].hasPrefix("  Groups   Activity"))
        #expect(lines[2].hasPrefix(" JOBS") && lines[2].contains("+"))
        #expect(lines[3].hasPrefix(" ▾ Certificates"))
        #expect(lines[4].hasPrefix("   ● Renew certificates"))
        #expect(lines[5].hasPrefix("     Mondays at 09:30"))
        #expect(frame.find("▾ Nightly backup") != nil && frame.find("● Check disk space") != nil)
        #expect(frame.find("Prune old backups") != nil && frame.find("Failed") != nil)
        // The line between the panes, and the job beside it.
        let edge = try #require(frame.find("│"))
        #expect(edge.x == 30)
        #expect(lines[0].contains("▸ Certificates · 1 of 2"))
        #expect(lines[1].contains("Renew certificates") && lines[1].hasSuffix("▶ Run now"))
        #expect(lines[2].contains("/scripts/renew-certs.sh"))
        #expect(lines[4].contains("Runs   Output   Script   Configuration"))
        #expect(lines[5].contains("Mondays at 09:30") && lines[5].contains("Next run "))
        // The bottom line: keys, and who runs the jobs.
        #expect(lines[29].contains("↑↓ move") && lines[29].contains("? help") && lines[29].contains("q quit"))
        // In a narrow window the keys in the middle give way; help and quit stay.
        let narrow = app.render(width: 62, height: 20).lines[19]
        #expect(narrow.contains("↑↓ move") && narrow.contains("? help  q quit") && !narrow.contains("delete"))
        #expect(lines[29].hasSuffix("Running jobs here"))
        // Nothing is drawn past the edges.
        #expect(lines.allSatisfy { Cells.width(of: $0) <= 100 })
        // The selected row is filled across the sidebar, the others are not.
        let selected = try #require(frame.find("● Renew certificates"))
        #expect(frame.style(at: Point(1, selected.y)).background == Palette.dark.selection)
        #expect(frame.style(at: Point(1, selected.y + 2)).background == .standard)
        // The colours mean what they mean in the app.
        let failed = try #require(frame.find("● Prune old backups"))
        #expect(frame.style(at: failed).foreground == Palette.dark.fail)
        #expect(frame.style(at: try #require(frame.find("● Dump databases"))).foreground == Palette.dark.ok)

        let small = app.render(width: 80, height: 24)
        save(small, "02-job-80x24")
        #expect(small.lines.allSatisfy { Cells.width(of: $0) <= 80 })
        #expect(small.find("Renew certificates") != nil && small.find("▶ Run now") != nil)
        let tiny = app.render(width: 40, height: 10)
        #expect(tiny.text.contains("Make the window larger"))
    }

    @Test func movingWithTheKeys() async throws {
        let folder = Folder()
        folder.sample()
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        model.show(.group("certificates"))
        _ = app.render(width: 100, height: 30)
        app.press(KeyPress(.down))
        #expect(model.shown == .job("certificates/renew-certificates"))
        app.press(KeyPress(.down), "j")
        #expect(model.shown == .group("nightly-backup"))
        app.press("k")
        #expect(model.shown == .job("certificates/reload-proxy"))
        // Left goes from a job to its group, and from an open group folds it; Right unfolds it.
        app.press(KeyPress(.left))
        #expect(model.shown == .group("certificates"))
        app.press(KeyPress(.left))
        #expect(!model.isExpanded("certificates"))
        var frame = app.render(width: 100, height: 30)
        #expect(sidebar(frame).contains(" ▸ Certificates") && !sidebar(frame).contains("Reload proxy"))
        // Folded shut, the group says how many jobs it has.
        #expect(frame.lines[3].hasPrefix(" ▸ Certificates") && frame.lines[3].contains(" 2"))
        app.press(KeyPress(.right))
        #expect(model.isExpanded("certificates"))
        app.press(" ")
        #expect(!model.isExpanded("certificates"))
        app.press(" ")
        // Right on an open group, Return, and Tab all go to the main pane; Tab and Escape come back.
        #expect(app.focus == .sidebar)
        app.press(KeyPress(.right))
        #expect(app.focus == .detail)
        app.press(KeyPress(.tab))
        #expect(app.focus == .sidebar)
        app.press(KeyPress(.enter))
        #expect(app.focus == .detail)
        app.press(KeyPress(.escape))
        #expect(app.focus == .sidebar)
        // The selection is drawn quieter in the pane that has not got the keys.
        app.press(KeyPress(.tab))
        frame = app.render(width: 100, height: 30)
        let row = try #require(frame.find("▾ Certificates"))
        #expect(frame.style(at: row).background == Palette.dark.selectionIdle)
        app.press(KeyPress(.tab), KeyPress(.end))
        #expect(model.shown == .job("pull-repos"))
        app.press(KeyPress(.home))
        #expect(model.shown == .group("certificates"))

        // Activity lists every job by what it did last.
        app.press("a")
        #expect(model.sidebar == .activity)
        frame = app.render(width: 100, height: 30)
        save(frame, "03-activity-100x30")
        #expect(frame.find("TODAY") != nil && frame.find("EARLIER") != nil && frame.find("NOT RUN YET") != nil)
        #expect(frame.find("▾ Certificates") == nil)
        app.press("g")
        #expect(model.sidebar == .groups)
        // The tabs by number.
        model.show(.job("check-disk"))
        app.press("3")
        #expect(model.tab == .script && app.focus == .detail)
        app.press("1")
        #expect(model.tab == .runs)
    }

    @Test func aLongListScrollsWithTheSelection() async throws {
        let folder = Folder()
        folder.sample()
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        app.model.show(.group("certificates"))
        var frame = app.render(width: 80, height: 16)
        #expect(sidebar(frame).contains("JOBS") && !sidebar(frame).contains("Pull repositories"))
        // More below than fits is marked at the edge.
        #expect(sidebar(frame).contains("↓") && !sidebar(frame).contains("↑"))
        app.press(KeyPress(.end))
        frame = app.render(width: 80, height: 16)
        save(frame, "04-scrolled-80x16")
        #expect(sidebar(frame).contains("Pull repositories") && !sidebar(frame).contains("JOBS") && sidebar(frame).contains("↑"))
        // The last row sits on the last line above the keys.
        #expect(frame.lines[14].hasPrefix("   Every 30 min"))
        app.press(KeyPress(.home))
        frame = app.render(width: 80, height: 16)
        #expect(frame.lines[2].hasPrefix(" JOBS") && frame.lines[3].hasPrefix(" ▾ Certificates"))
        // The wheel scrolls the list without moving the selection.
        app.handle(.mouse(Mouse(.wheelDown, .none, at: Point(5, 8))))
        frame = app.render(width: 80, height: 16)
        #expect(!sidebar(frame).contains("JOBS") && app.model.shown == .group("certificates"))
        app.handle(.mouse(Mouse(.wheelUp, .none, at: Point(5, 8))))
        app.handle(.mouse(Mouse(.wheelUp, .none, at: Point(5, 8))))
        frame = app.render(width: 80, height: 16)
        #expect(frame.find("JOBS") != nil)
    }

    @Test func theMouse() async throws {
        let folder = Folder()
        folder.sample()
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        model.show(.group("certificates"))
        var frame = app.render(width: 100, height: 30)
        // A click on a row shows it; a click on a group's arrow folds it.
        #expect(app.click("Reload proxy", in: frame))
        #expect(model.shown == .job("certificates/reload-proxy") && app.focus == .sidebar)
        frame = app.render(width: 100, height: 30)
        #expect(app.click("▾ Nightly backup", in: frame))
        #expect(!model.isExpanded("nightly-backup") && model.shown == .job("certificates/reload-proxy"))
        frame = app.render(width: 100, height: 30)
        #expect(app.click("Nightly backup", in: frame))
        #expect(model.shown == .group("nightly-backup"))
        // The two ways to list, the tabs, and the way back to the group.
        frame = app.render(width: 100, height: 30)
        #expect(app.click("Activity", in: frame))
        #expect(model.sidebar == .activity)
        frame = app.render(width: 100, height: 30)
        #expect(app.click("Groups", in: frame))
        model.show(.job("certificates/reload-proxy"))
        frame = app.render(width: 100, height: 30)
        #expect(app.click("Configuration", in: frame))
        #expect(model.tab == .configuration && app.focus == .detail)
        frame = app.render(width: 100, height: 30)
        #expect(app.click("▸ Certificates · 2 of 2", in: frame))
        #expect(model.shown == .group("certificates"))

        // Dragging the line between the panes makes the sidebar wider or narrower, within limits.
        frame = app.render(width: 100, height: 30)
        app.handle(.mouse(Mouse(.press, .left, at: Point(30, 10))))
        app.handle(.mouse(Mouse(.drag, .left, at: Point(36, 11))))
        #expect(model.settings.terminalSidebarWidth == 36)
        frame = app.render(width: 100, height: 30)
        #expect(frame.find("│")?.x == 36)
        app.handle(.mouse(Mouse(.drag, .left, at: Point(90, 11))))
        #expect(model.settings.terminalSidebarWidth == 40)
        app.handle(.mouse(Mouse(.drag, .left, at: Point(3, 11))))
        #expect(model.settings.terminalSidebarWidth == 22)
        app.handle(.mouse(Mouse(.release, .left, at: Point(3, 11))))
        // Once let go, moving the pointer changes nothing.
        app.handle(.mouse(Mouse(.drag, .left, at: Point(33, 11))))
        #expect(model.settings.terminalSidebarWidth == 22)
        frame = app.render(width: 100, height: 30)
        save(frame, "05-narrow-sidebar-100x30")
        #expect(frame.lines.allSatisfy { Cells.width(of: $0) <= 100 })
        // The keys do the same.
        app.press(">", ">")
        #expect(model.settings.terminalSidebarWidth == 26)
        app.press("<")
        #expect(model.settings.terminalSidebarWidth == 24)
    }

    @Test func helpAndTheTerminalsOwnColours() async throws {
        let folder = Folder()
        folder.job("alpha")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        app.press("?")
        var frame = app.render(width: 80, height: 24)
        save(frame, "06-help-80x24")
        #expect(frame.find("Scheduler: keys") != nil && frame.find("Run now") != nil && frame.find("alpha") == nil)
        #expect(frame.lines[23].contains("any key close"))
        frame = app.render(width: 120, height: 40)
        save(frame, "07-help-120x40")
        #expect(frame.find("Quit") != nil)
        app.press("x")
        frame = app.render(width: 80, height: 24)
        #expect(frame.find("Scheduler: keys") == nil && frame.find("alpha") != nil)

        // A light terminal gets the light colours once it says what its background is.
        app.handle(.background(red: 1, green: 1, blue: 1))
        #expect(app.palette == .light)
        frame = app.render(width: 80, height: 24)
        #expect(frame.style(at: try #require(frame.find("● alpha"))).background == Palette.light.selection)
        app.handle(.background(red: 0.1, green: 0.1, blue: 0.12))
        #expect(app.palette == .dark)
        // With no colours at all, what is selected is inverted.
        app.colorless = true
        frame = app.render(width: 80, height: 24)
        let row = try #require(frame.find("● alpha"))
        #expect(frame.style(at: row).inverse && frame.style(at: row).background == .standard)
    }

    @Test func withNoJobsItSaysHowToStart() async throws {
        let folder = Folder()
        try FileManager.default.createDirectory(at: folder.jobs, withIntermediateDirectories: true)
        let model = folder.makeModel()
        model.keeper.start()
        #expect(await eventually { model.session != nil })
        defer { model.keeper.stop() }
        let app = TUIApp(model: model)
        let frame = app.render(width: 80, height: 24)
        save(frame, "08-no-jobs-80x24")
        #expect(frame.find("No jobs yet.") != nil && frame.find("No jobs yet") != nil)
        #expect(frame.find("Add a job to run a script at a set time, every") != nil)
        #expect(app.click("New job", in: frame))
        await model.settled()
        #expect(model.session?.entries.count == 1)
    }
}
