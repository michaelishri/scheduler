import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// The words of the question on screen, on one line, without its box.
@MainActor
func dialog(_ frame: Frame) -> String {
    guard let top = frame.find("╭"), let bottom = frame.find("╯") else { return "" }
    let inside = Rect(x: top.x + 1, y: top.y + 1, width: bottom.x - top.x - 1, height: bottom.y - top.y - 1)
    return frame.text(in: inside).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

@MainActor
@Suite(.serialized) struct ManagingTests {
    /// The screen once every request made so far has been answered.
    private func settled(_ app: TUIApp, _ width: Int = 100, _ height: Int = 30) async -> Frame {
        await app.model.settled()
        return app.render(width: width, height: height)
    }

    @Test func theConfigurationForm() async throws {
        let folder = Folder()
        folder.job("alpha")
        folder.script("scripts/other.sh", "#!/bin/sh\necho other\n")
        folder.script("scripts/offline.sh", "#!/bin/sh\necho offline\n")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        app.press("4")
        #expect(model.tab == .configuration && app.focus == .detail)
        var frame = app.render(width: 100, height: 30)
        save(frame, "20-configuration-manual-100x30")
        var pane = mainPane(frame)
        #expect(pane.contains("Name") && pane.contains("Script") && pane.contains("Schedule"))
        #expect(pane.contains("At a time") && pane.contains("Every…") && pane.contains("Manual only"))
        #expect(pane.contains("No schedule. This job runs only when you start it."))
        // With no schedule there is nothing to pause.
        #expect(!pane.contains("Enabled"))
        #expect(pane.contains("Changes are saved to alpha.yaml as you make them."))
        #expect(pane.contains("Deleting moves the job’s file to the Trash.") && pane.contains("Delete job…"))
        #expect(frame.lines[29].contains("↑↓ field") && frame.lines[29].contains("⏎ change"))

        // Return on the name types over it; Return again keeps it, and the file and the sidebar follow.
        app.press(KeyPress(.enter))
        frame = app.render(width: 100, height: 30)
        #expect(frame.cursor != nil && frame.lines[29].contains("⏎ keep") && frame.lines[29].contains("Esc cancel"))
        app.press(.control("u"))
        app.type("Check the disk")
        // What is typed is not a command: r does not run the job.
        #expect(model.session?.isRunning("alpha") == false)
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(folder.read("jobs/alpha.yaml")?.contains("name: Check the disk") == true)
        #expect(sidebar(frame).contains("● Check the disk") && frame.cursor == nil)
        // A name cannot be empty: the field stays open and says why. Escape drops what was typed.
        app.press(KeyPress(.enter), .control("u"), KeyPress(.enter))
        frame = app.render(width: 100, height: 30)
        #expect(frame.cursor != nil && frame.lines[29].hasSuffix("A job needs a name."))
        app.press(KeyPress(.escape))
        #expect(app.render(width: 100, height: 30).cursor == nil && model.session?.entry("alpha")?.job.name == "Check the disk")

        // The script: a path with no file says so; Tab finishes a name as a shell does.
        app.press(KeyPress(.down), KeyPress(.enter), .control("u"))
        app.type("\(folder.url.path)/scripts/o")
        app.press(KeyPress(.tab))
        #expect(app.formEdit?.text == "\(folder.url.path)/scripts/o")
        app.type("f")
        app.press(KeyPress(.tab))
        #expect(app.formEdit?.text == "\(folder.url.path)/scripts/offline.sh")
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.run == "\(folder.url.path)/scripts/offline.sh")
        app.press(KeyPress(.enter))
        app.type("x")
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(mainPane(frame).contains("No file was found at this path."))
        app.press(KeyPress(.enter), KeyPress(.backspace), KeyPress(.enter))
        frame = await settled(app)
        #expect(!mainPane(frame).contains("No file was found"))

        // The schedule: Right moves to "Every…", which starts at 15 minutes.
        app.press(KeyPress(.down), KeyPress(.left))
        frame = await settled(app)
        save(frame, "21-configuration-every-100x30")
        pane = mainPane(frame)
        #expect(model.session?.entry("alpha")?.job.schedule == .every(minutes: 15))
        #expect(pane.contains("Every") && pane.contains("15") && pane.contains("minutes") && pane.contains("Enabled") && pane.contains("[x] On"))
        #expect(pane.contains("A paused job keeps its runs and can still be run by"))
        app.press(KeyPress(.down), KeyPress(.enter), .control("u"))
        app.type("0")
        app.press(KeyPress(.enter))
        #expect(app.render(width: 100, height: 30).lines[29].hasSuffix("Minutes are a whole number, 1 or more."))
        app.press(KeyPress(.backspace))
        app.type("45")
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(folder.read("jobs/alpha.yaml")?.contains("every: 45m") == true)
        // Paused from the form, and resumed with the key that does it everywhere.
        app.press(KeyPress(.down), KeyPress(.enter))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.enabled == false)
        #expect(mainPane(frame).contains("[ ] Off") && sidebar(frame).contains("Paused") && mainPane(frame).contains("Next run paused"))
        app.notice = nil
        #expect(app.render(width: 100, height: 30).lines[29].contains("Space resume"))
        app.press(KeyPress(.tab), " ")
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.enabled == true && !sidebar(frame).contains("Paused"))

        // "At a time": a time, how often, and chosen days.
        app.press(KeyPress(.tab), KeyPress(.up), KeyPress(.up), KeyPress(.left))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .at(TimeOfDay(hour: 9, minute: 0)!, days: []))
        #expect(mainPane(frame).contains("09:00") && mainPane(frame).contains("‹ Every day ›"))
        app.press(KeyPress(.down), KeyPress(.enter), .control("u"))
        app.type("7:5")
        app.press(KeyPress(.enter))
        #expect(app.render(width: 100, height: 30).lines[29].hasSuffix("A time looks like 09:30."))
        app.press(KeyPress(.backspace))
        app.type("05")
        app.press(KeyPress(.enter), KeyPress(.down), KeyPress(.right))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .at(TimeOfDay(hour: 7, minute: 5)!, days: Weekday.weekdays))
        #expect(mainPane(frame).contains("‹ Weekdays ›") && mainPane(frame).contains("Weekdays at 07:05"))
        app.press(KeyPress(.right))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .at(TimeOfDay(hour: 7, minute: 5)!, days: Weekday.weekend))
        app.press(KeyPress(.right))
        frame = await settled(app)
        save(frame, "22-configuration-days-100x30")
        #expect(mainPane(frame).contains("‹ Chosen days… ›") && mainPane(frame).contains("Mon") && mainPane(frame).contains("Runs only on the days picked."))
        // The days: Right moves along them, Space switches one on or off.
        app.press(KeyPress(.down), " ", KeyPress(.right), KeyPress(.right), " ")
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .at(TimeOfDay(hour: 7, minute: 5)!, days: [.mon, .wed, .sat, .sun]))
        // All seven days show, by their short names: the ones picked are filled, and the keys are on Wednesday.
        let tuesday = try #require(frame.find("Tue   Wed   Thu   Fri   Sat   Sun"))
        let wednesday = Point(tuesday.x + 6, tuesday.y)
        #expect(frame.style(at: wednesday).background == Palette.dark.accent && frame.style(at: wednesday).underline)
        #expect(frame.style(at: tuesday).background == Palette.dark.band && !frame.style(at: tuesday).underline)
        // Going back to a kind brings back what it was set to.
        app.press(KeyPress(.up), KeyPress(.up), KeyPress(.up), KeyPress(.right))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .every(minutes: 45))
        app.press(KeyPress(.right))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .manual && model.session?.entry("alpha")?.job.enabled == true)

        // The mouse: a click on a kind picks it, a click in a field types there.
        #expect(app.click("At a time", in: frame))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .at(TimeOfDay(hour: 7, minute: 5)!, days: [.mon, .wed, .sat, .sun]))
        #expect(app.click("Tue   Wed", in: frame))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.schedule == .at(TimeOfDay(hour: 7, minute: 5)!, days: [.mon, .tue, .wed, .sat, .sun]))
        // The name's field, five cells into its text.
        let label = try #require(frame.find("Name"))
        app.handle(.mouse(Mouse(.press, .left, at: Point(label.x + 11 + 1 + 5, label.y))))
        #expect(app.formEdit?.text == "Check the disk" && app.formEdit?.cursor == 5)
        app.handle(.paste(" all"))
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(model.session?.entry("alpha")?.job.name == "Check all the disk")
        // The last line of the form asks before deleting.
        app.press(KeyPress(.end), KeyPress(.enter))
        frame = app.render(width: 100, height: 30)
        save(frame, "23-delete-job-100x30")
        #expect(frame.find("Delete “Check all the disk”?") != nil)
        #expect(dialog(frame).contains("This moves alpha.yaml to the Trash and removes the job’s run history. The script itself is not touched."))
        app.press(KeyPress(.escape))
        #expect(model.deleteCandidate == nil && model.session?.entry("alpha") != nil)
        // At the smallest size the form still fits its pane and scrolls to the line the keys are on.
        let small = app.render(width: 60, height: 14)
        #expect(small.lines.allSatisfy { Cells.width(of: $0) <= 60 } && mainPane(small).contains("Delete job…"))
    }

    @Test(arguments: [false, true])
    func newRenameMoveReorderDelete(remote: Bool) async throws {
        let folder = Folder()
        folder.job("alpha")
        folder.job("beta", "#!/bin/sh\nsleep 30\n")
        let owner = remote ? folder.makeModel() : nil
        owner?.keeper.start()
        if let owner { #expect(await eventually { owner.keeper.phase == .owner }) }
        defer { owner?.keeper.stop() }
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        func ids() -> [String] { model.session?.entries.map(\.id) ?? [] }

        // A new job: made, shown, and ready to be set up.
        app.press("n")
        var frame = await settled(app)
        #expect(ids().contains("new-job") && model.shown == .job("new-job") && model.tab == .configuration)
        #expect(folder.exists("jobs/new-job.yaml"))
        // Renamed by asking for a name.
        app.press("c")
        frame = app.render(width: 100, height: 30)
        save(frame, "24-rename-100x30")
        #expect(frame.find("Rename job") != nil && frame.cursor != nil && frame.lines[29].contains("⏎ rename") && frame.lines[29].contains("Esc cancel"))
        app.press(.control("u"))
        app.type("Gamma")
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(model.session?.entry("new-job")?.job.name == "Gamma" && frame.find("Rename job") == nil)

        // A new group, by name. An empty name leaves the question open; Escape drops it.
        app.press("N")
        frame = app.render(width: 100, height: 30)
        #expect(frame.find("New group") != nil && frame.find("Create") != nil)
        app.press(.control("u"), KeyPress(.enter))
        #expect(model.namePrompt != nil)
        app.press(KeyPress(.escape))
        #expect(model.namePrompt == nil && model.session?.groups.isEmpty == true)
        app.press("N", .control("u"))
        app.handle(.paste("Night\nly"))
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(model.session?.groups.map(\.name) == ["Night ly"] && model.shown == .group("night-ly"))
        // The group is renamed the same way, and its file with it.
        app.press("c", .control("u"))
        app.type("Nightly")
        app.press(KeyPress(.enter))
        frame = await settled(app)
        let group = try #require(model.session?.groups.first)
        #expect(group.name == "Nightly" && model.shown == .group(group.id))

        // Moving a job into the group: a menu of where it can go.
        model.show(.job("alpha"))
        app.press(KeyPress(.tab), "m")
        frame = app.render(width: 100, height: 30)
        save(frame, "25-move-100x30")
        #expect(frame.find("Move “alpha” to") != nil && frame.find("Nightly") != nil && frame.find("New group…") != nil && frame.find("No group") == nil)
        #expect(frame.lines[29].contains("↑↓ choose"))
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(ids().contains("\(group.id)/alpha") && model.shown == .job("\(group.id)/alpha"))
        #expect(mainPane(frame).contains("▸ Nightly · 1 of 1"))
        // A new job in the group, from the menu that asks which kind of new.
        app.press("n")
        frame = app.render(width: 100, height: 30)
        #expect(frame.find("New job in “Nightly”") != nil)
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(model.session?.group(group.id)?.jobIDs == ["\(group.id)/alpha", "\(group.id)/new-job"])
        #expect(model.shown == .job("\(group.id)/new-job"))
        // K and J change the order, from the job and from the group's page.
        app.press("K")
        frame = await settled(app)
        #expect(model.session?.group(group.id)?.jobIDs == ["\(group.id)/new-job", "\(group.id)/alpha"])
        app.press("K")
        frame = await settled(app)
        #expect(model.session?.group(group.id)?.jobIDs == ["\(group.id)/new-job", "\(group.id)/alpha"])
        model.show(.group(group.id))
        app.press(KeyPress(.tab))
        _ = app.render(width: 100, height: 30)
        if app.focus != .detail { app.press(KeyPress(.tab)) }
        app.press("J")
        frame = await settled(app)
        #expect(model.session?.group(group.id)?.jobIDs == ["\(group.id)/alpha", "\(group.id)/new-job"])
        #expect(app.groupRow == 1 && mainPane(frame).contains("2 ● New job"))
        // Out of the group again: "No group" is offered now.
        app.press("m")
        frame = app.render(width: 100, height: 30)
        #expect(frame.find("No group") != nil)
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(ids().contains("new-job") && model.session?.group(group.id)?.jobIDs == ["\(group.id)/alpha"])

        // A job that is running cannot be moved, and the screen says so in the app's words.
        model.show(.job("beta"))
        app.press("r")
        #expect(await eventually { model.session?.isRunning("beta") == true })
        app.press("m", KeyPress(.enter))
        frame = await settled(app)
        save(frame, "26-alert-100x30")
        #expect(dialog(frame) == "Scheduler Stop the job first: it cannot be moved while it is running. OK")
        app.press(KeyPress(.enter))
        #expect(model.alertMessage == nil && ids().contains("beta"))
        app.press("s")
        #expect(await eventually { model.session?.isRunning("beta") == false })

        // Deleting asks first, and the answer that starts highlighted is Cancel.
        model.show(.job("new-job"))
        app.press("d")
        frame = app.render(width: 100, height: 30)
        #expect(frame.find("Delete “Gamma”?") != nil && frame.find("Delete job") != nil)
        #expect(frame.style(at: try #require(frame.find("Cancel"))).background == Palette.dark.accent)
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(ids().contains("new-job") && model.deleteCandidate == nil)
        app.press("d", KeyPress(.right))
        frame = app.render(width: 100, height: 30)
        #expect(frame.style(at: try #require(frame.find("Delete job"))).background == Palette.dark.failFill)
        app.press(KeyPress(.enter))
        frame = await settled(app)
        #expect(!ids().contains("new-job") && folder.exists("trash/new-job.yaml") && !folder.exists("jobs/new-job.yaml"))
        #expect(model.shown != nil && model.shown != .job("new-job"))
        // A group goes with its jobs' history, and says so.
        // On a group's page the keys act on the row that is picked; from the sidebar, on the group.
        model.show(.group(group.id))
        app.focus = .detail
        app.press(KeyPress(.delete))
        #expect(dialog(app.render(width: 100, height: 30)).contains("Delete “alpha”? This takes the job out of night-ly.yaml"))
        app.press(KeyPress(.escape))
        app.focus = .sidebar
        app.press(KeyPress(.delete))
        frame = app.render(width: 100, height: 30)
        save(frame, "27-delete-group-100x30")
        #expect(dialog(frame).contains("Delete “Nightly”? This moves night-ly.yaml to the Trash and removes the run history of its job. The scripts themselves are not touched."))
        #expect(app.click("Delete group", in: frame))
        frame = await settled(app)
        #expect(model.session?.groups.isEmpty == true && model.shown != nil)
        // What is left: the job that was never in the group, and the one that was taken out of it.
        #expect(ids().sorted() == ["beta", "new-job-2"])
    }

    @Test func aBrokenFileSaysWhatIsWrongAndCanBePutBack() async throws {
        let folder = Folder()
        folder.job("alpha")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        let good = try #require(folder.read("jobs/alpha.yaml"))
        folder.write("jobs/alpha.yaml", "name: alpha\nrun: [not, a, path\n")
        app.press(.control("r"))
        var frame = await settled(app)
        #expect(await eventually { model.session?.entry("alpha")?.error != nil })
        frame = app.render(width: 100, height: 30)
        save(frame, "28-file-error-100x30")
        let pane = mainPane(frame)
        #expect(pane.contains("! alpha.yaml has an error"))
        #expect(pane.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains("Scheduler is still using the last valid settings: Manual."))
        #expect(pane.contains("Restore last valid file") && pane.contains("Open in editor") && sidebar(frame).contains("File error"))
        #expect(frame.style(at: try #require(frame.find("! alpha.yaml"))).foreground == Palette.dark.fail)
        // The file can be opened in the person's editor from here.
        var opened: [URL] = []
        app.openInEditor = { opened.append($0) }
        #expect(app.click("Open in editor", in: frame))
        #expect(opened.map(\.lastPathComponent) == ["alpha.yaml"])
        #expect(app.click("Restore last valid file", in: frame))
        frame = await settled(app)
        #expect(await eventually { model.session?.entry("alpha")?.error == nil })
        #expect(folder.read("jobs/alpha.yaml") == good && !mainPane(app.render(width: 100, height: 30)).contains("has an error"))

        // The keys that go to the editor and to Finder.
        var revealed: [URL] = []
        app.reveal = { revealed.append($0) }
        app.press("e", "E", "o")
        #expect(opened.map(\.lastPathComponent) == ["alpha.yaml", "alpha.sh", "alpha.yaml"] && revealed.map(\.lastPathComponent) == ["alpha.sh"])
    }

    @Test func quittingAsksOnlyWhenSomethingWouldBeLost() async throws {
        let folder = Folder()
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let app = await folder.makeApp()
        defer { app.model.keeper.stop() }
        let model = app.model
        var quits = 0
        app.onQuit = { quits += 1 }
        // Nothing running: it just quits.
        app.press("q")
        #expect(quits == 1)
        // A job running here would be stopped: it asks, and Cancel is what Return gives.
        app.press("r")
        #expect(await eventually { model.session?.isRunning("slow") == true })
        app.press("q")
        var frame = app.render(width: 100, height: 30)
        save(frame, "29-quit-100x30")
        #expect(quits == 1 && frame.find("A job is still running.") != nil)
        #expect(dialog(frame).contains("Quitting stops them. Scheduled jobs do not run while Scheduler is not open."))
        #expect(dialog(frame).hasSuffix("Cancel Quit and Stop"))
        app.press(KeyPress(.enter))
        #expect(quits == 1 && app.render(width: 100, height: 30).find("A job is still running.") == nil)
        app.press(.control("c"), KeyPress(.right), KeyPress(.enter))
        #expect(quits == 2)

        // A copy connected to this one stops nothing by quitting, so it is not asked.
        let client = await folder.makeApp()
        defer { client.model.keeper.stop() }
        #expect(client.model.connectionLine == "Connected to another terminal" && client.model.runningCount == 1)
        var clientQuits = 0
        client.onQuit = { clientQuits += 1 }
        client.press("q")
        #expect(clientQuits == 1)
        // And with it connected, the copy that runs the jobs says who carries on.
        app.press("q")
        frame = app.render(width: 100, height: 30)
        #expect(dialog(frame).contains("Quitting stops them. Another copy of Scheduler that is open carries on with the schedule."))
        app.press(KeyPress(.escape), "s")
        #expect(await eventually { model.session?.isRunning("slow") == false })
    }
}
