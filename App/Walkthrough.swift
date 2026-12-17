#if DEBUG
import AppKit
import SchedulerCore

/// A self-driving check of the real app, for development only (not in release builds).
///
/// Start the app with `SCHEDULER_HOME=<throwaway folder>` and `SCHEDULER_WALKTHROUGH=<output folder>`
/// (`make walkthrough` does both). It creates sample jobs in the throwaway folder, performs the main
/// actions through the same model calls the buttons make, saves a picture of the window after each
/// step plus a log of what it found, then quits. It never touches the real jobs folder.
@MainActor
enum Walkthrough {
    private static var current: Run?

    static var isRequested: Bool {
        let environment = ProcessInfo.processInfo.environment
        return !(environment["SCHEDULER_WALKTHROUGH"] ?? "").isEmpty && !(environment["SCHEDULER_HOME"] ?? "").isEmpty
    }

    /// Writes the sample jobs. Call before the engine loads.
    static func prepare(model: AppModel) {
        guard isRequested, let output = ProcessInfo.processInfo.environment["SCHEDULER_WALKTHROUGH"] else { return }
        let run = Run(model: model, output: URL(fileURLWithPath: output, isDirectory: true))
        run.writeSamples()
        current = run
    }

    static func runIfRequested(model: AppModel, delegate: AppDelegate) {
        guard let run = current else { return }
        Task { @MainActor in
            await run.main()
            run.finish()
            delegate.quitWithoutAsking = true
            NSApp.terminate(nil)
        }
    }

    @MainActor
    final class Run {
        let model: AppModel
        let output: URL
        let home: URL
        var lines: [String] = []
        var failures = 0
        var main: NSWindow?

        init(model: AppModel, output: URL) {
            self.model = model
            self.output = output
            home = model.engine.locations.jobs.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        }

        // MARK: Samples

        func write(_ relative: String, _ text: String, executable: Bool = false) {
            let url = home.appendingPathComponent(relative)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
            if executable { chmod(url.path, 0o755) }
        }

        func writeSamples() {
            let scripts = home.appendingPathComponent("scripts").path
            write("scripts/check-disk.sh", """
            #!/bin/bash
            # Warn when the startup disk is nearly full.
            limit=90
            used=$(df -P / | awk 'NR==2 { gsub("%", "", $5); print $5 }')
            echo "Startup disk is ${used}% full (limit ${limit}%)"
            if [ "$used" -ge "$limit" ]; then
              echo "warning: disk is nearly full" >&2
              exit 1
            fi
            echo "OK"

            """, executable: true)
            write("scripts/slow-backup.sh", """
            #!/bin/bash
            echo "Starting backup of 40 folders"
            for i in $(seq 1 40); do
              echo "[$i/40] copied folder-$i"
              sleep 0.25
            done
            echo "Backup finished"

            """, executable: true)
            write("scripts/renew-certs.sh", """
            #!/bin/bash
            echo "Requesting certificate for example.test"
            echo "error: challenge failed for example.test" >&2
            exit 3

            """, executable: true)
            write("scripts/heartbeat.py", """
            #!/usr/bin/env python3
            import datetime

            def main():
                now = datetime.datetime.now()
                print(f"heartbeat at {now:%H:%M:%S}")  # one line per run

            if __name__ == "__main__":
                main()

            """, executable: true)
            write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(scripts)/check-disk.sh\nevery: 15m\n")
            write("jobs/slow-backup.yaml", "name: Back up documents\nrun: \(scripts)/slow-backup.sh\nat: \"02:00\"\n")
            write("jobs/renew-certs.yaml", "name: Renew certificates\nrun: \(scripts)/renew-certs.sh\nat: \"09:30\"\ndays: [mon]\nenabled: false\n")
            write("jobs/heartbeat.yaml", "name: Heartbeat\nrun: \(scripts)/heartbeat.py\nevery: 1m\n")
        }

        // MARK: Helpers

        func check(_ what: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
            if !passed { failures += 1 }
            let extra = passed ? "" : "  <- \(detail())"
            lines.append("\(passed ? "PASS" : "FAIL")  \(what)\(extra)")
        }

        func note(_ text: String) { lines.append("      \(text)") }

        func pause(_ seconds: Double) async {
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
        }

        @discardableResult
        func until(_ timeout: Double = 6, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                await pause(0.05)
            }
            return condition()
        }

        var window: NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.contentView != nil && !($0 is NSPanel) }
        }

        /// The window exactly as the window server shows it. This is the app's own window, which an
        /// app may read without the screen-recording permission. The call is looked up by name because
        /// the current SDK no longer declares it.
        func screenshot(_ window: NSWindow) -> CGImage? {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
            let capture = unsafeBitCast(symbol, to: Capture.self)
            let onlyThisWindow: UInt32 = 1 << 3
            let withoutShadowAtFullResolution: UInt32 = 1 | (1 << 3)
            return capture(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadowAtFullResolution)?.takeRetainedValue()
        }

        func picture(_ name: String, of target: NSWindow? = nil) async {
            await pause(0.7)
            guard let window = target ?? window else {
                check("picture \(name)", false, "no window")
                return
            }
            window.displayIfNeeded()
            guard let image = screenshot(window), image.width > 16 else {
                check("picture \(name)", false, "the window could not be captured")
                return
            }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try? data?.write(to: output.appendingPathComponent(name + ".png"))
        }

        func finish() {
            lines.append("")
            lines.append(failures == 0 ? "All checks passed." : "\(failures) check(s) FAILED.")
            try? lines.joined(separator: "\n").write(to: output.appendingPathComponent("walkthrough.log"), atomically: true, encoding: .utf8)
        }

        func entry(_ id: String) -> JobEntry? { model.engine.jobs.entry(id) }

        func fileText(_ id: String) -> String {
            (try? String(contentsOf: model.engine.jobs.fileURL(for: id), encoding: .utf8)) ?? "<missing>"
        }

        // MARK: The walk

        func main() async {
            let engine = model.engine
            await until(10) { self.window != nil }
            guard let window else {
                check("the main window opened", false)
                return
            }
            check("the main window opened", true)
            main = window
            window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)

            check("four sample jobs loaded", engine.jobs.entries.count == 4, "\(engine.jobs.entries.map(\.id))")
            check("the paused job is not scheduled", engine.scheduler.nextRuns["renew-certs"] == nil)
            check("the other jobs have a next run", engine.scheduler.nextRuns.count == 3, "\(engine.scheduler.nextRuns.keys.sorted())")

            // A quick run that succeeds.
            model.selection = "check-disk"
            model.tab = .runs
            await picture("01-no-runs-yet")
            model.runNow("check-disk")
            await until { !engine.isRunning("check-disk") && engine.runs.latest("check-disk") != nil }
            let disk = engine.runs.latest("check-disk")
            check("Run now ran the script through the login shell", disk?.status == .succeeded && disk?.trigger == .manual, "\(String(describing: disk))")
            check("its output was captured", disk.map { engine.runs.output(of: $0).contains("OK\n") } ?? false, disk.map { engine.runs.output(of: $0) } ?? "")
            await picture("02-runs-succeeded")

            // A run that fails.
            model.selection = "renew-certs"
            model.runNow("renew-certs")
            await until { !engine.isRunning("renew-certs") && engine.runs.latest("renew-certs") != nil }
            let certs = engine.runs.latest("renew-certs")
            check("a paused job can still be run by hand, and exit 3 is a failure", certs?.status == .failed && certs?.exitCode == 3, "\(String(describing: certs))")
            check("the paused job shows as paused", engine.status(of: "renew-certs") == .paused)
            await picture("03-failed-run-paused-job")

            // A slow run, watched live.
            model.selection = "slow-backup"
            model.runNow("slow-backup")
            await pause(1.6)
            let live = engine.runs.latest("slow-backup")
            let early = live.map { engine.runs.output(of: $0) } ?? ""
            check("the slow job is running", engine.isRunning("slow-backup") && live?.status == .running)
            check("output arrives while it runs", early.contains("[3/40]") && !early.contains("Backup finished"), early)
            await picture("04-live-on-runs-tab")
            model.tab = .output
            await picture("05-live-on-output-tab")
            model.follow = false
            await pause(1.0)
            await picture("06-follow-off")
            model.follow = true
            await pause(0.3)
            model.stop("slow-backup")
            let stopped = await until(8) { !engine.isRunning("slow-backup") }
            let after = engine.runs.latest("slow-backup")
            check("Stop ended the run", stopped && after?.status == .stopped, "\(String(describing: after))")
            check("the output so far was kept", after.map { engine.runs.output(of: $0).contains("[3/40]") } ?? false)
            await picture("07-stopped-on-output-tab")

            // Run it again so there are two runs to step between.
            model.runNow("slow-backup")
            await pause(0.8)
            model.stop("slow-backup")
            await until(8) { !engine.isRunning("slow-backup") }
            check("two runs are listed, newest first", model.runs(of: "slow-backup").count == 2)
            model.step("slow-backup", older: true)
            check("Older shows the first run", model.shownRun(of: "slow-backup")?.id == after?.id)
            check("Newer is offered, Older is not", model.canStep("slow-backup", older: false) && !model.canStep("slow-backup", older: true))
            model.tab = .runs
            await picture("08-older-run-picked")

            // Configuration: edits in the app are written to the file.
            model.selection = "check-disk"
            model.tab = .configuration
            await picture("09-configuration-every")
            if var job = entry("check-disk")?.job {
                job.schedule = .at(TimeOfDay(hour: 9, minute: 30)!, days: [.mon, .wed])
                model.update(job)
            }
            check("a schedule change is written to the YAML file", fileText("check-disk").hasSuffix("at: \"09:30\"\ndays: [mon, wed]\n"), fileText("check-disk"))
            check("and reschedules the job", engine.scheduler.nextRuns["check-disk"].map { Calendar.current.component(.minute, from: $0) == 30 } ?? false)
            await picture("10-configuration-at")

            // The file edited in another app.
            let scripts = home.appendingPathComponent("scripts").path
            write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(scripts)/check-disk.sh\nevery: 30m\n")
            let loaded = await until { self.entry("check-disk")?.job.schedule == .every(minutes: 30) }
            check("an edit made outside the app loads by itself", loaded)

            // The file broken in another app.
            write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(scripts)/check-disk.sh\nevry: 30m\n")
            let broke = await until { self.entry("check-disk")?.error != nil }
            let broken = entry("check-disk")
            check("a broken file is reported with its line", broke && broken?.error?.description == "Line 3: Unknown key “evry”. Did you mean “every”?", "\(String(describing: broken?.error))")
            check("the job keeps its last valid settings", broken?.hasValidSettings == true && broken?.job.schedule == .every(minutes: 30))
            check("and stays scheduled", engine.scheduler.nextRuns["check-disk"] != nil && engine.status(of: "check-disk") == .fileError)
            await picture("11-file-error-configuration")
            model.tab = .runs
            await picture("12-file-error-runs")
            model.restoreLastValid("check-disk")
            check("Restore rewrites the file from the last valid settings", entry("check-disk")?.error == nil && fileText("check-disk").hasSuffix("every: 30m\n"), fileText("check-disk"))

            // New job, then delete it.
            model.newJob()
            check("New job creates a file and opens Configuration", model.selection == "new-job" && model.tab == .configuration && fileText("new-job") == "name: New job\nrun: \"\"\nevery: 60m\n", fileText("new-job"))
            check("a job with no script is not scheduled", engine.scheduler.nextRuns["new-job"] == nil)
            await picture("13-new-job")
            var trashed: URL?
            engine.jobs.trash = { url in
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                trashed = result as URL?
            }
            if let created = entry("new-job") { model.delete(created) }
            let inTrash = trashed.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            check("Delete moves the job file to the Trash", entry("new-job") == nil && inTrash && !FileManager.default.fileExists(atPath: engine.jobs.fileURL(for: "new-job").path), "\(String(describing: trashed))")
            check("and selects a neighbouring job", model.selection != nil && model.selection != "new-job", "\(String(describing: model.selection))")
            if let trashed {
                // Tidy up: this file was made by the walkthrough.
                let removed = (try? FileManager.default.removeItem(at: trashed)) != nil
                note(removed ? "Removed the walkthrough's file from the Trash again." : "Left in the Trash: \(trashed.path)")
            }
            await picture("14-after-delete")

            await later()

            // Close the window: the schedule keeps going.
            let before = model.runs(of: "heartbeat").filter { $0.trigger == .schedule }.count
            window.close()
            await pause(0.5)
            check("the window closed", !window.isVisible)
            if ProcessInfo.processInfo.environment["SCHEDULER_WALKTHROUGH_QUICK"] != nil {
                note("Quick mode: skipped waiting for a scheduled run.")
                return
            }
            let fired = await until(75) { self.model.runs(of: "heartbeat").filter { $0.trigger == .schedule && $0.status == .succeeded }.count > before }
            let beat = model.runs(of: "heartbeat").first
            check("the app keeps running and a scheduled run fires with the window closed", fired, "\(String(describing: beat))")
            if let beat {
                check("it started on the minute", Calendar.current.component(.second, from: beat.start) <= 2, "\(beat.start)")
                check("the Python script ran", engine.runs.output(of: beat).contains("heartbeat at "), engine.runs.output(of: beat))
            }
        }

        func find(_ root: NSView?, _ matches: (NSView) -> Bool) -> NSView? {
            guard let root else { return nil }
            if matches(root) { return root }
            for child in root.subviews {
                if let hit = find(child, matches) { return hit }
            }
            return nil
        }

        var menuBarButtons: [NSStatusBarButton] {
            // A hidden menu bar item keeps its window, so count only the ones on screen.
            NSApp.windows.filter(\.isVisible).compactMap { find($0.contentView, { $0 is NSStatusBarButton }) as? NSStatusBarButton }
        }

        /// The menu bar items behind those buttons. Their window keeps the item in an undeclared
        /// property, so it is asked for by name and skipped if a future system drops it.
        var menuBarItems: [NSStatusItem] {
            let selector = NSSelectorFromString("statusItem")
            return NSApp.windows.compactMap { window in
                guard window.responds(to: selector) else { return nil }
                return window.perform(selector)?.takeUnretainedValue() as? NSStatusItem
            }
        }

        func later() async {
            await menuBar()
        }

        func menuBar() async {
            let engine = model.engine
            await until { !self.menuBarButtons.isEmpty }
            check("the menu bar icon is shown", menuBarButtons.count == 1 && menuBarItems.first?.isVisible == true, "\(menuBarButtons.count) \(menuBarItems.map(\.isVisible))")
            model.settings.showMenuBarIcon = false
            let hidden = await until(3) { self.menuBarItems.allSatisfy { !$0.isVisible } }
            check("switching the setting off hides it", hidden && !menuBarItems.isEmpty, "\(menuBarItems.map(\.isVisible))")
            model.settings.showMenuBarIcon = true
            let shown = await until(3) { self.menuBarItems.contains { $0.isVisible } }
            check("switching it on brings it back", shown, "\(menuBarItems.map(\.isVisible))")

            // Open the popover the way a click does, with one job running.
            model.runNow("slow-backup")
            await pause(1.2)
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            menuBarButtons.first?.performClick(nil)
            var popover: NSWindow?
            await until(4) {
                popover = NSApp.windows.first { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
                return popover != nil
            }
            check("clicking the icon opens the popover", popover != nil)
            if let popover {
                await picture("15-menu-bar-popover", of: popover)
                popover.close()
            }
            model.stop("slow-backup")
            await until(8) { !engine.isRunning("slow-backup") }
        }
    }
}
#endif
