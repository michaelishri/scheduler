import Foundation
import SchedulerControl
import SchedulerCore
import Testing
@testable import SchedulerTUI

/// The screen model, as the copy that runs the jobs and as a copy connected to another.
@MainActor
@Suite struct ModelTests {
    let folder = Folder()

    /// The model under test, and the model of the copy that runs the jobs (the same one unless `remote`).
    private func start(remote: Bool) async -> (model: TUIModel, owner: TUIModel) {
        let owner = folder.makeModel()
        owner.keeper.start()
        #expect(await eventually { owner.keeper.phase == .owner })
        guard remote else { return (owner, owner) }
        let client = folder.makeModel()
        client.keeper.start()
        #expect(await eventually { client.keeper.remote != nil })
        return (client, owner)
    }

    private func sample() {
        let quick = folder.script("quick.sh", "#!/bin/sh\necho ok\n")
        folder.write("jobs/nightly.yaml", "name: Nightly\njobs:\n  - id: dump\n    name: Dump\n    run: \(quick)\n  - id: sync\n    name: Sync\n    run: \(quick)\n")
        // A time of day, so that no test is likely to be running when it comes round.
        folder.write("jobs/alpha.yaml", "name: Alpha\nrun: \(quick)\nat: \"03:07\"\n")
        folder.write("jobs/beta.yaml", "name: Beta\nrun: \(quick)\n")
    }

    private func describe(_ rows: [SidebarRow]) -> [String] {
        rows.map { row in
            switch row {
            case .heading(let title): "# \(title)"
            case .group(let group, let running, let failed, let expanded): "\(expanded ? "v" : ">") \(group.name) \(group.jobIDs.count) r\(running) f\(failed)"
            case .job(let entry, let status, let detail, let indented): "\(indented ? "  " : "")\(entry.job.name) [\(status.badge)] \(detail)"
            }
        }
    }

    @Test(arguments: [false, true])
    func itOpensOnTheFirstJobAndListsWhatTheAppLists(remote: Bool) async throws {
        sample()
        let (model, owner) = await start(remote: remote)
        defer { model.keeper.stop(); owner.keeper.stop() }
        let alphaSchedule = ScheduleText.summary(.at(TimeOfDay(hour: 3, minute: 7)!, days: []))
        #expect(alphaSchedule.contains("03:07"))
        #expect(model.shown == .job("nightly/dump"))
        #expect(model.connectionLine == (remote ? "Connected to another terminal" : "Running jobs here"))
        #expect(describe(model.sidebarRows()) == [
            "# JOBS",
            "v Nightly 2 r0 f0",
            "  Dump [New] Manual",
            "  Sync [New] Manual",
            "Alpha [New] \(alphaSchedule)",
            "Beta [New] Manual",
        ])
        // Folding a group hides its jobs, and is remembered where the app remembers it.
        model.toggleExpanded("nightly")
        #expect(describe(model.sidebarRows())[1...2] == ["> Nightly 2 r0 f0", "Alpha [New] \(alphaSchedule)"])
        #expect(model.settings.collapsedGroups == ["nightly"])
        #expect(await eventually { owner.settings.collapsedGroups == ["nightly"] } || !remote)
        // Picking a job in a folded group opens the group.
        model.selection = "nightly/sync"
        #expect(model.isExpanded("nightly"))

        // Activity: what ran last comes first, under a heading for when.
        model.runNow("beta")
        await model.settled()
        #expect(await eventually { model.session?.latest("beta")?.status == .succeeded })
        model.sidebar = .activity
        let activity = describe(model.sidebarRows())
        #expect(activity.first == "# TODAY")
        #expect(activity[1].hasPrefix("Beta [] "))
        #expect(activity[2] == "# NOT RUN YET")
        #expect(activity[3...] == ["Alpha [New] Not run yet", "Dump [New] Not run yet · Nightly", "Sync [New] Not run yet · Nightly"])
    }

    @Test(arguments: [false, true])
    func movingThroughTheSidebar(remote: Bool) async throws {
        sample()
        let (model, owner) = await start(remote: remote)
        defer { model.keeper.stop(); owner.keeper.stop() }
        model.step(down: false)
        #expect(model.shown == .group("nightly"))
        // The heading above is not a place to stop.
        model.step(down: false)
        #expect(model.shown == .group("nightly"))
        var seen: [Shown] = []
        for _ in 0..<6 {
            model.step(down: true)
            seen.append(model.shown!)
        }
        #expect(seen == [.job("nightly/dump"), .job("nightly/sync"), .job("alpha"), .job("beta"), .job("beta"), .job("beta")])
        #expect(model.selectedEntry?.job.name == "Beta" && model.selectedGroup == nil && model.contextGroup == nil)
        model.selection = "nightly/sync"
        #expect(model.contextGroup?.id == "nightly")
        // Folded groups are stepped over as one line.
        model.groupSelection = "nightly"
        model.toggleExpanded("nightly")
        model.step(down: true)
        #expect(model.shown == .job("alpha"))
    }

    @Test(arguments: [false, true])
    func managingJobs(remote: Bool) async throws {
        sample()
        let (model, owner) = await start(remote: remote)
        defer { model.keeper.stop(); owner.keeper.stop() }

        model.newJob()
        await model.settled()
        #expect(model.selection == "new-job" && model.tab == .configuration)
        #expect(folder.exists("jobs/new-job.yaml"))
        var job = try #require(model.selectedEntry?.job)
        job.run = folder.script("made.sh", "#!/bin/sh\necho made\n")
        job.schedule = .every(minutes: 5)
        model.update(job)
        await model.settled()
        #expect(model.selectedEntry?.job.run == job.run)
        #expect(model.session?.status(of: "new-job") == .new)
        model.setEnabled("new-job", false)
        await model.settled()
        #expect(model.session?.status(of: "new-job") == .paused)

        model.askToRename(job: try #require(model.selectedEntry))
        #expect(model.namePrompt?.title == "Rename job" && model.namePrompt?.text == "New job" && model.namePrompt?.confirm == "Rename")
        // An empty name leaves the question open.
        model.namePrompt?.text = "   "
        model.commitNamePrompt()
        #expect(model.namePrompt != nil)
        model.namePrompt?.text = " Made here "
        model.commitNamePrompt()
        await model.settled()
        #expect(model.namePrompt == nil && model.selectedEntry?.job.name == "Made here")

        // Deleting what is shown shows its neighbour, and the runs tab.
        model.delete(try #require(model.selectedEntry))
        await model.settled()
        #expect(model.selection == "beta" && model.tab == .runs)
        #expect(!folder.exists("jobs/new-job.yaml"))
        // Deleting the only job left in a group shows the group.
        model.selection = "nightly/dump"
        model.delete(try #require(model.selectedEntry))
        await model.settled()
        #expect(model.selection == "nightly/sync")
        model.delete(try #require(model.selectedEntry))
        await model.settled()
        #expect(model.shown == .group("nightly"))
        model.deleteGroup(try #require(model.selectedGroup))
        await model.settled()
        #expect(model.shown == .job("alpha"))
        #expect(model.session?.groups.isEmpty == true && model.alertMessage == nil)
    }

    @Test(arguments: [false, true])
    func groupsAndMoving(remote: Bool) async throws {
        sample()
        folder.job("slow", "#!/bin/sh\nsleep 30\n")
        let (model, owner) = await start(remote: remote)
        defer { model.keeper.stop(); owner.keeper.stop() }

        // A new group made for a job takes the job, and the selection follows it to its new id.
        model.selection = "alpha"
        model.askForNewGroup(moving: "alpha")
        #expect(model.namePrompt?.title == "New group" && model.namePrompt?.confirm == "Create")
        model.namePrompt?.text = "Web"
        model.commitNamePrompt()
        await model.settled()
        #expect(await eventually { model.selection == "web/alpha" })
        #expect(model.session?.group("web")?.jobIDs == ["web/alpha"])
        // A new group on its own is shown.
        model.askForNewGroup()
        model.namePrompt?.text = "Empty"
        model.commitNamePrompt()
        await model.settled()
        #expect(model.shown == .group("empty"))

        model.move("beta", toGroup: "web")
        await model.settled()
        #expect(model.session?.group("web")?.jobIDs == ["web/alpha", "web/beta"])
        model.reorder("web", from: 1, to: 0)
        await model.settled()
        #expect(model.session?.group("web")?.jobIDs == ["web/beta", "web/alpha"])
        model.selection = "web/beta"
        model.removeFromGroup("web/beta")
        await model.settled()
        #expect(await eventually { model.selection == "beta" })
        model.askToRename(group: try #require(model.session?.group("web")))
        model.namePrompt?.text = "Website"
        model.commitNamePrompt()
        await model.settled()
        #expect(model.session?.groups.map(\.name).sorted() == ["Empty", "Nightly", "Website"])

        // A running job stays where it is, and the app's words say why.
        model.runNow("slow")
        await model.settled()
        model.move("slow", toGroup: "empty")
        await model.settled()
        #expect(model.alertMessage == "Stop the job first: it cannot be moved while it is running.")
        model.alertMessage = nil
        model.stop("slow")
        await model.settled()
        // What cannot be done is said, with why.
        model.move("beta", toGroup: "nowhere")
        await model.settled()
        #expect(model.alertMessage?.hasPrefix("The job could not be moved. ") == true)
    }

    @Test(arguments: [false, true])
    func runsAreStartedAndSteppedThrough(remote: Bool) async throws {
        sample()
        let (model, owner) = await start(remote: remote)
        defer { model.keeper.stop(); owner.keeper.stop() }
        #expect(model.shownRun(of: "alpha") == nil && !model.canStep("alpha", older: true))
        for _ in 0..<3 {
            model.runNow("alpha")
            await model.settled()
            let count = model.runs(of: "alpha").count
            #expect(await eventually { model.runs(of: "alpha").count == count && model.session?.isRunning("alpha") == false })
            // Run ids are made from the second they start in.
            try await Task.sleep(for: .milliseconds(30))
        }
        let runs = model.runs(of: "alpha")
        #expect(runs.count == 3)
        #expect(model.shownRun(of: "alpha") == runs[0])
        #expect(model.canStep("alpha", older: true) && !model.canStep("alpha", older: false))
        model.step("alpha", older: true)
        #expect(model.shownRun(of: "alpha") == runs[1])
        // A picked run stays picked when a newer one arrives...
        model.follow = false
        model.session.map { _ in owner.keeper.local?.engine.runNow("alpha") }
        #expect(await eventually { model.runs(of: "alpha").count == 4 && model.session?.isRunning("alpha") == false })
        #expect(model.shownRun(of: "alpha")?.id == runs[1].id)
        // ...and running it from here goes back to the newest, following its output.
        model.runNow("alpha")
        await model.settled()
        #expect(model.follow && model.shownRun(of: "alpha")?.id == model.runs(of: "alpha").first?.id)
        model.pick(run: runs[2].id, of: "alpha")
        #expect(model.shownRun(of: "alpha")?.id == runs[2].id)
        #expect(!model.canStep("alpha", older: true))
        #expect(model.logURL(of: runs[2]).path.hasSuffix("support/runs/alpha/\(runs[2].id).log"))
        #expect(try String(contentsOf: model.logURL(of: runs[2]), encoding: .utf8) == "ok\n")

        model.runGroup("nightly", mode: .together)
        await model.settled()
        #expect(await eventually { model.session?.latest("nightly/sync")?.status == .succeeded && model.session?.isRunningGroup("nightly") == false })
        #expect(model.runningCount == 0)
        model.stopGroup("nightly")
        await model.settled()
        #expect(model.alertMessage == nil)
    }

    @Test func whenTheOwnerQuitsTheScreenCarriesOnWithWhatItShowed() async throws {
        sample()
        let (model, owner) = await start(remote: true)
        model.selection = "alpha"
        model.tab = .output
        owner.keeper.stop()
        #expect(await eventually { model.keeper.phase == .owner })
        #expect(model.connectionLine == "Running jobs here")
        #expect(model.shown == .job("alpha") && model.tab == .output)
        model.runNow("alpha")
        await model.settled()
        #expect(await eventually { model.session?.latest("alpha")?.status == .succeeded })
        #expect(model.alertMessage == nil)
        model.keeper.stop()
        // Asked for after the end: said, not ignored and not a crash.
        model.runNow("alpha")
        #expect(model.alertMessage == "Scheduler is reconnecting. Try again in a moment.")
    }

    @Test func aJobDeletedByAnotherCopyLeavesTheScreenOnSomethingReal() async throws {
        sample()
        let (model, owner) = await start(remote: true)
        defer { model.keeper.stop(); owner.keeper.stop() }
        model.selection = "nightly/sync"
        owner.delete(try #require(owner.session?.entry("nightly/sync")))
        await owner.settled()
        // Its group is the nearest thing still there.
        #expect(await eventually { model.shown == .group("nightly") })
        owner.deleteGroup(try #require(owner.session?.group("nightly")))
        await owner.settled()
        #expect(await eventually { model.shown == .job("alpha") })
    }

    @Test func scriptsAreOpenedEditedAndSaved() async throws {
        sample()
        let (model, owner) = await start(remote: false)
        defer { owner.keeper.stop() }
        model.selection = "alpha"
        let entry = try #require(model.selectedEntry)
        #expect(model.currentDocument == nil)
        model.openDocument(for: entry)
        let document = try #require(model.currentDocument)
        #expect(document.text == "#!/bin/sh\necho ok\n" && model.unsavedDocuments.isEmpty)
        document.text += "echo more\n"
        #expect(model.unsavedDocuments.count == 1)
        model.save(document)
        #expect(folder.read("quick.sh") == "#!/bin/sh\necho ok\necho more\n" && model.unsavedDocuments.isEmpty)
        #expect(model.fileURL(of: entry).path == folder.jobs.appendingPathComponent("alpha.yaml").path)
        // Beta runs the same script, so the open script outlives Alpha.
        model.delete(entry)
        await model.settled()
        #expect(model.documents.count == 1)
    }
}
