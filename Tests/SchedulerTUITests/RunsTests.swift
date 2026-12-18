import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// The main pane's part of a frame, as one text.
@MainActor
func mainPane(_ frame: Frame) -> String {
    let edge = frame.find("│")?.x ?? 30
    return frame.text(in: Rect(x: edge + 1, y: 0, width: frame.width - edge - 1, height: frame.height - 1)).joined(separator: "\n")
}

@MainActor
@Suite(.serialized) struct RunsTests {
    @Test func theRunsTableAndTheOutputUnderIt() async throws {
        let folder = Folder()
        folder.sample()
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        model.show(.job("check-disk"))
        app.press(KeyPress(.tab))
        var frame = app.render(width: 100, height: 30)
        save(frame, "10-runs-100x30")
        var pane = mainPane(frame)
        #expect(pane.contains("Runs") && pane.contains("Pick a run to read its output."))
        #expect(pane.contains("Started") && pane.contains("Trigger") && pane.contains("Duration") && pane.contains("Result"))
        // Seven runs: five show, and the edge says there are more below.
        #expect(pane.components(separatedBy: "Succeeded").count - 1 == 5 && pane.contains("↓") && !pane.contains("↑"))
        #expect(pane.contains("Schedule") && pane.contains("2.0s"))
        // The newest run is picked, and its output is shown from the end, because it is followed.
        let newest = try #require(model.runs(of: "check-disk").first)
        #expect(model.shownRun(of: "check-disk") == newest)
        #expect(pane.contains("[x] Follow output") && pane.contains("exit 0 · 2.0s") && pane.contains("日本語の行") && pane.contains("line 60"))
        #expect(!pane.contains("$ /"))
        // The picked run is filled; a colour says how each run ended.
        let first = try #require(frame.find("Succeeded"))
        #expect(frame.style(at: first).foreground == Palette.dark.ok && frame.style(at: first).background == Palette.dark.selection)
        #expect(frame.style(at: Point(first.x, first.y + 1)).background == .standard)
        // The output sits on its own panel.
        let exit = try #require(frame.find("exit 0"))
        #expect(frame.style(at: exit).background == Palette.dark.panel)

        // Down picks older runs, scrolling the table; their output replaces the newest one's.
        app.press(KeyPress(.down), KeyPress(.down), KeyPress(.down))
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk")[3])
        frame = app.render(width: 100, height: 30)
        pane = mainPane(frame)
        #expect(pane.contains("/: 61% used") && pane.contains("$ /") && !pane.contains("line 60"))
        app.press(KeyPress(.down), KeyPress(.down), KeyPress(.down), KeyPress(.down))
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk").last)
        frame = app.render(width: 100, height: 30)
        #expect(mainPane(frame).contains("↑") && !mainPane(frame).contains("↓"))
        // The brackets do the same from anywhere, and a click picks a run.
        app.press(KeyPress(.tab), "]", "]")
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk")[4])
        app.press("[")
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk")[5])
        app.press(KeyPress(.tab), KeyPress(.up), KeyPress(.up), KeyPress(.up), KeyPress(.up), KeyPress(.up), KeyPress(.up))
        #expect(model.shownRun(of: "check-disk") == newest)
        frame = app.render(width: 100, height: 30)
        let third = try #require(frame.find("Succeeded"))
        app.handle(.mouse(Mouse(.press, .left, at: Point(third.x, third.y + 2))))
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk")[2])
    }

    @Test func scrollingTheOutput() async throws {
        let folder = Folder()
        folder.sample()
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        model.show(.job("check-disk"))
        // Return on a run opens it at full size, on the Output tab.
        app.press(KeyPress(.tab), KeyPress(.enter))
        #expect(model.tab == .output)
        var frame = app.render(width: 80, height: 24)
        save(frame, "11-output-80x24")
        var pane = mainPane(frame)
        #expect(pane.contains("Output") && pane.contains("‹") && pane.contains("[x] Follow output"))
        #expect(pane.contains("exit 0 · 2.0s") && pane.contains("日本語の行"))
        // More than fits: a mark at the edge, at the bottom while the end is in view.
        let mark = try #require(frame.find("▐"))
        #expect(mark.y == 22)
        // Scrolling up stops following and moves the view; the mark moves with it.
        app.press(KeyPress(.up))
        #expect(!model.follow)
        frame = app.render(width: 80, height: 24)
        pane = mainPane(frame)
        #expect(pane.contains("[ ] Follow output") && !pane.contains("exit 0") && pane.contains("日本語の行"))
        app.press(KeyPress(.pageUp))
        frame = app.render(width: 80, height: 24)
        #expect(!mainPane(frame).contains("line 60") && (frame.find("▐")?.y ?? 99) < 22)
        // Home goes to the command the run began with; a long line is wrapped, not cut.
        app.press(KeyPress(.home))
        frame = app.render(width: 80, height: 24)
        pane = mainPane(frame)
        #expect(pane.contains("$ /") && pane.contains("line 1 xxxxxxxxxx") && pane.contains("line 7 xxxx"))
        #expect(frame.find("▐")?.y == 8)
        let wrapped = try #require(frame.find("line 7 xxxx"))
        #expect(frame.line(wrapped.y + 1).contains("xxxxxxxx") && !frame.line(wrapped.y + 1).contains("line"))
        #expect(frame.lines.allSatisfy { Cells.width(of: $0) <= 80 })
        // End and following both bring the newest output back; the wheel scrolls too.
        app.press(KeyPress(.end))
        #expect(mainPane(app.render(width: 80, height: 24)).contains("exit 0 · 2.0s"))
        app.handle(.mouse(Mouse(.wheelUp, .none, at: Point(50, 15))))
        #expect(!mainPane(app.render(width: 80, height: 24)).contains("exit 0 · 2.0s"))
        app.press("f")
        #expect(model.follow && mainPane(app.render(width: 80, height: 24)).contains("exit 0 · 2.0s"))
        app.handle(.mouse(Mouse(.wheelUp, .none, at: Point(50, 15))))
        #expect(!model.follow)
        frame = app.render(width: 80, height: 24)
        #expect(app.click("[ ] Follow output", in: frame))
        #expect(model.follow)
        // Older and newer runs, by the buttons beside the heading.
        frame = app.render(width: 80, height: 24)
        #expect(app.click("‹", in: frame))
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk")[1])
        frame = app.render(width: 80, height: 24)
        #expect(app.click("›", in: frame))
        #expect(model.shownRun(of: "check-disk") == model.runs(of: "check-disk")[0])
        // What the run printed can be copied.
        var copied = ""
        app.copyText = { copied = $0 }
        app.press("y")
        #expect(copied.hasPrefix("line 1 ") && copied.hasSuffix("日本語の行\n"))
        #expect(app.render(width: 80, height: 24).lines[23].hasSuffix("Output copied"))
    }

    @Test(arguments: [false, true])
    func aRunIsStartedWatchedAndStopped(remote: Bool) async throws {
        let folder = Folder()
        folder.sample()
        // As a client, the jobs run in another copy and the output is read from its log file.
        let owner = remote ? folder.makeModel() : nil
        owner?.keeper.start()
        if let owner { #expect(await eventually { owner.keeper.phase == .owner }) }
        defer { owner?.keeper.stop() }
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        #expect(model.connectionLine == (remote ? "Connected to another terminal" : "Running jobs here"))
        model.show(.job("certificates/renew-certificates"))
        var frame = app.render(width: 100, height: 30)
        #expect(frame.lines[29].contains("r run now"))
        app.press("r")
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("Waiting for the DNS record to appear…") })
        frame = app.render(width: 100, height: 30)
        save(frame, remote ? "12-running-as-client-100x30" : "12-running-100x30")
        let pane = mainPane(frame)
        #expect(pane.contains("■ Stop") && !pane.contains("▶ Run now"))
        #expect(pane.contains("Output ● Live") && pane.contains("Running…") && pane.contains("Manual"))
        #expect(pane.contains("Checking 3 certificates…") && pane.contains("example.test: 61 days left, skipping"))
        // The sidebar says so too, and Activity counts what is running.
        #expect(sidebar(frame).contains("Running") && frame.lines[0].contains("Activity ● 1"))
        // A long name gives way to the word beside it.
        let dot = try #require(frame.find("● Renew certifica… Running"))
        #expect(frame.style(at: dot).foreground == Palette.dark.run)
        #expect(frame.lines[29].contains("s stop") && !frame.lines[29].contains("run now"))
        // The time it has taken moves on with the clock.
        let later = app.render(width: 100, height: 30, now: Date().addingTimeInterval(75))
        #expect(mainPane(later).contains("1:1"))
        // Pressing r again does not start it twice.
        app.press("r")
        await model.settled()
        #expect(model.runs(of: "certificates/renew-certificates").filter { $0.status == .running }.count == 1)

        app.press("s")
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("stopped · ") })
        frame = app.render(width: 100, height: 30)
        #expect(mainPane(frame).contains("▶ Run now") && mainPane(frame).contains("Stopped") && !mainPane(frame).contains("● Live"))
        #expect(!frame.lines[0].contains("●"))
        // The button does what the key does.
        #expect(app.click("▶ Run now", in: frame))
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("■ Stop") })
        frame = app.render(width: 100, height: 30)
        #expect(app.click("■ Stop", in: frame))
        #expect(await eventually { model.session?.isRunning("certificates/renew-certificates") == false })
        #expect(model.runs(of: "certificates/renew-certificates").prefix(2).allSatisfy { $0.status == .stopped })
    }

    @Test func aGroupIsRunInOrderAndTogether() async throws {
        let folder = Folder()
        let slow = folder.script("slow.sh", "#!/bin/sh\nsleep 0.6\necho done\n")
        folder.write("jobs/release.yaml", "name: Release\njobs:\n  - name: Build\n    run: \(slow)\n  - name: Publish\n    run: \(slow)\n")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        model.show(.group("release"))
        var frame = app.render(width: 100, height: 30)
        save(frame, "13-group-100x30")
        var pane = mainPane(frame)
        #expect(pane.contains("Release") && pane.contains("▶ Run all in order") && pane.contains("Run all together"))
        #expect(pane.contains("2 jobs") && pane.contains("No scheduled runs") && pane.contains("jobs/release.yaml"))
        #expect(pane.contains("1 ● Build") && pane.contains("2 ● Publish") && pane.contains("Not run yet"))
        // The "Next run" column shows when the pane is wide enough for it.
        #expect(!pane.contains("Next run") && !pane.contains("Not scheduled"))
        let wide = app.render(width: 120, height: 40)
        save(wide, "14-group-120x40")
        #expect(mainPane(wide).contains("Next run") && mainPane(wide).contains("Not scheduled"))
        #expect(pane.contains("Run all in order (R) starts these one after another"))
        #expect(frame.lines[29].contains("R run all"))

        app.press("R")
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("Running in order · job 1 of 2") })
        frame = app.render(width: 100, height: 30)
        pane = mainPane(frame)
        #expect(pane.contains("■ Stop") && !pane.contains("Run all in order ") && pane.contains("Started just now by hand") || pane.contains("by hand"))
        #expect(pane.contains("Running · ") && pane.contains("Waiting"))
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("Running in order · job 2 of 2") })
        #expect(mainPane(app.render(width: 100, height: 30)).contains("Done · "))
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("All succeeded last time") })
        #expect(model.runs(of: "release/build").first?.trigger == .group)

        // Together: both at once, and Stop ends them.
        app.press("T")
        #expect(await eventually { mainPane(app.render(width: 100, height: 30)).contains("Running together · 2 of 2 still running") })
        frame = app.render(width: 100, height: 30)
        #expect(frame.lines[0].contains("Activity ● 2") && frame.lines[29].contains("s stop"))
        app.press("s")
        #expect(await eventually { model.session?.state.running.isEmpty == true && model.session?.isRunningGroup("release") == false })
        #expect(model.runs(of: "release/build").first?.status == .stopped && model.runs(of: "release/publish").first?.status == .stopped)
        pane = mainPane(app.render(width: 100, height: 30))
        #expect(pane.contains("Stopped · Today") && pane.contains("▶ Run all in order"))

        // On the group's page the keys pick a row; r runs that job alone, Return opens it.
        app.press(KeyPress(.tab), KeyPress(.down))
        #expect(app.targetEntry?.id == "release/publish")
        frame = app.render(width: 100, height: 30)
        let picked = try #require(frame.find("2 ● Publish"))
        #expect(frame.style(at: picked).background == Palette.dark.selection)
        app.press("r")
        #expect(await eventually { model.session?.isRunning("release/publish") == true })
        #expect(model.session?.isRunning("release/build") == false)
        #expect(await eventually { model.runs(of: "release/publish").first?.status == .succeeded })
        #expect(model.runs(of: "release/publish").first?.trigger == .manual)
        app.press(KeyPress(.enter))
        #expect(model.shown == .job("release/publish"))
        // The buttons on the page do the same.
        model.show(.group("release"))
        frame = app.render(width: 100, height: 30)
        #expect(app.click("Run all together", in: frame))
        #expect(await eventually { model.session?.groupRuns("release")?.mode == .together })
        frame = app.render(width: 100, height: 30)
        #expect(app.click("■ Stop", in: frame))
        #expect(await eventually { model.session?.state.running.isEmpty == true })
    }
}

extension SchedulerSession {
    func groupRuns(_ id: String) -> GroupRun? { state.groupRuns[id] }
}
