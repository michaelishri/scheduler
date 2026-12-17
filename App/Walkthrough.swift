#if DEBUG
import AppKit
import SchedulerCore
import SwiftUI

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

    /// `SCHEDULER_GALLERY=<output folder>` (with `SCHEDULER_HOME`) fills the app with the design's sample
    /// jobs and saves a picture of each screen the design shows, for comparing the two side by side.
    static var galleryOutput: String? {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["SCHEDULER_GALLERY"], !output.isEmpty, !(environment["SCHEDULER_HOME"] ?? "").isEmpty else { return nil }
        return output
    }

    /// Writes the sample jobs. Call before the engine loads.
    static func prepare(model: AppModel) {
        if let output = galleryOutput {
            let run = Run(model: model, output: URL(fileURLWithPath: output, isDirectory: true))
            run.writeGallery()
            current = run
            return
        }
        guard isRequested, let output = ProcessInfo.processInfo.environment["SCHEDULER_WALKTHROUGH"] else { return }
        let run = Run(model: model, output: URL(fileURLWithPath: output, isDirectory: true))
        run.writeSamples()
        current = run
    }

    static func runIfRequested(model: AppModel, delegate: AppDelegate) {
        guard let run = current else { return }
        Task { @MainActor in
            if galleryOutput != nil {
                await run.gallery()
            } else {
                await run.main()
            }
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
            echo "Starting backup of 80 folders"
            for i in $(seq 1 80); do
              echo "[$i/80] copied folder-$i"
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

        // MARK: Gallery

        func writeGallery() {
            let scripts = Job.abbreviate(home.appendingPathComponent("scripts"))
            write("scripts/backup-photos.sh", """
            #!/bin/bash
            # Copy new photos to the archive disk and record a snapshot.
            echo "Mounting /Volumes/Archive… done"
            echo "rsync: 1,284 files checked, 24 to copy (268 MB)"
            for i in $(seq 4801 4824); do
              echo "copied 2026-12-16/IMG_$i.HEIC"
              sleep 0.35
            done
            echo "Verifying checksums… ok"
            echo "Snapshot $(date +%F) written"

            """, executable: true)
            write("scripts/check-disk.sh", """
            #!/bin/bash
            # Warn when any volume is above the threshold.
            set -euo pipefail

            THRESHOLD=85
            VOLUMES="/dev/disk3s1 /dev/disk5s2"

            df -H $VOLUMES
            worst=$(df $VOLUMES | tail -n +2 | tr -s " " | cut -d " " -f 5 \\
              | tr -d "%" | sort -n | tail -n 1)

            if [ "$worst" -ge "$THRESHOLD" ]; then
              echo "WARNING: a volume is at ${worst}%"
              exit 1
            fi
            echo "OK: all volumes under the ${THRESHOLD}% threshold"

            """, executable: true)
            write("scripts/renew-certs.sh", """
            #!/bin/bash
            # Renew any certificate that expires within 21 days.
            set -euo pipefail

            DOMAINS="example.test files.example.test api.example.test"

            echo "Checking 3 certificates…"
            for domain in $DOMAINS; do
                days=$(cert-days-left "$domain")
                if [ "$days" -gt 21 ]; then
                    echo "$domain: valid for $days days, skipping"
                else
                    echo "$domain: renewing…"
                    renew-cert "$domain"
                    echo "$domain: renewed, valid for 90 days"
                fi
            done
            reload-web-server
            echo "Reloaded web server"

            """, executable: true)
            write("scripts/pull-repos.sh", "#!/bin/bash\necho \"Fetching 6 repositories…\"\necho \"All up to date\"\n", executable: true)
            write("scripts/rotate-logs.sh", "#!/bin/bash\necho \"Compressing 4 log files…\"\necho \"Removed 2 archives older than 30 days\"\necho \"Done\"\n", executable: true)

            write("jobs/backup-photos.yaml", "name: Backup photos\nrun: \(scripts)/backup-photos.sh\nat: \"02:00\"\n")
            write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(scripts)/check-disk.sh\nevery: 15m\n")
            write("jobs/renew-certs.yaml", "name: Renew certificates\nrun: \(scripts)/renew-certs.sh\nat: \"09:30\"\ndays: [mon]\n")
            write("jobs/pull-repos.yaml", "name: Pull repositories\nrun: \(scripts)/pull-repos.sh\nevery: 30m\n")
            write("jobs/rotate-logs.yaml", "name: Rotate logs\nrun: \(scripts)/rotate-logs.sh\nat: \"23:45\"\nenabled: false\n")

            // Five earlier runs of each job, as the design shows them.
            let store = RunStore(root: model.engine.runs.root)
            let calendar = Calendar.current
            let now = Date()
            func add(_ job: String, _ start: Date, _ seconds: Double, _ output: String, failed: Bool = false) {
                let run = store.begin(jobID: job, trigger: .schedule, at: start)
                store.append(run.id, text: output)
                store.finish(run.id, status: failed ? .failed : .succeeded, exitCode: failed ? 1 : 0, signal: nil, at: start.addingTimeInterval(seconds))
            }
            func lastSlots(every minutes: Int, count: Int) -> [Date] {
                let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
                let floored = calendar.date(from: parts)!.addingTimeInterval(-Double((parts.minute ?? 0) % minutes) * 60)
                return (0..<count).map { floored.addingTimeInterval(-Double($0 * minutes) * 60) }.reversed()
            }
            func lastDays(hour: Int, minute: Int, count: Int, weekday: Int? = nil) -> [Date] {
                var found: [Date] = []
                var day = now
                while found.count < count {
                    if let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), at < now,
                       weekday == nil || calendar.component(.weekday, from: at) == weekday {
                        found.append(at)
                    }
                    day = calendar.date(byAdding: .day, value: -1, to: day)!
                }
                return found.reversed()
            }
            let photos = (4801...4824).map { "copied 2026-12-16/IMG_\($0).HEIC" }.joined(separator: "\n")
            for start in lastDays(hour: 2, minute: 0, count: 5) {
                add("backup-photos", start, 252, "Mounting /Volumes/Archive… done\nrsync: 1,284 files checked, 24 to copy (268 MB)\n\(photos)\nVerifying checksums… ok\nSnapshot 2026-12-17 written\n")
            }
            for start in lastSlots(every: 15, count: 5) {
                add("check-disk", start, 0.4, "Filesystem      Size   Used  Avail  Use%\n/dev/disk3s1   460Gi  312Gi  148Gi   68%\n/dev/disk5s2   1.8Ti  1.1Ti  700Gi   61%\nOK: all volumes under the 85% threshold\n")
            }
            let mondays = lastDays(hour: 9, minute: 30, count: 4, weekday: 2)
            for (index, start) in mondays.enumerated() {
                if index == mondays.count - 1 {
                    add("renew-certs", start, 31.2, "Checking 3 certificates…\nexample.test: valid for 61 days, skipping\nfiles.example.test: valid for 44 days, skipping\napi.example.test: renewing…\nerror: challenge failed: connection timed out\n", failed: true)
                } else {
                    add("renew-certs", start, 2.8, "Checking 3 certificates…\nexample.test: valid for 68 days, skipping\nfiles.example.test: valid for 51 days, skipping\napi.example.test: valid for 30 days, skipping\nReloaded web server\n")
                }
            }
            for start in lastSlots(every: 30, count: 5) {
                add("pull-repos", start, 6.3, "Fetching 6 repositories…\nAll up to date\n")
            }
            for start in lastDays(hour: 23, minute: 45, count: 5) {
                add("rotate-logs", start, 1.1, "Compressing 4 log files…\nRemoved 2 archives older than 30 days\nDone\n")
            }
        }

        func gallery() async {
            let engine = model.engine
            await until(10) { self.window != nil }
            guard let window else {
                check("the main window opened", false, NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) mask=\($0.styleMask.rawValue) title=\($0.title)" }.joined(separator: "; "))
                return
            }
            main = window
            // The design's window is 1020 by 790.
            window.setFrame(NSRect(x: 60, y: 60, width: 1020, height: 790), display: true)
            window.makeKeyAndOrderFront(nil)

            model.selection = "check-disk"
            model.tab = .runs
            await picture("01-runs")
            model.tab = .output
            await picture("02-output")
            model.tab = .configuration
            await picture("03-configuration-every")
            model.selection = "renew-certs"
            await picture("04-configuration-at")

            // A file with a mistake in it.
            let good = fileText("check-disk")
            write("jobs/check-disk.yaml", good.replacingOccurrences(of: "every:", with: "evry:"))
            await until { self.entry("check-disk")?.error != nil }
            model.selection = "check-disk"
            await picture("05-file-error")
            model.tab = .runs
            await picture("06-file-error-runs")
            model.restoreLastValid("check-disk")
            await until { self.entry("check-disk")?.error == nil }

            // The delete question.
            model.selection = "rotate-logs"
            model.tab = .configuration
            model.deleteCandidate = entry("rotate-logs")
            await picture("07-delete")
            model.deleteCandidate = nil

            // A run in progress.
            model.selection = "backup-photos"
            model.tab = .runs
            model.runNow("backup-photos")
            await until(12) { engine.runs.latest("backup-photos").map { engine.runs.output(of: $0).contains("IMG_4812") } ?? false }
            await picture("08-live")
            model.tab = .output
            await picture("09-live-output")
            await popoverPicture("10-popover-live")
            model.stop("backup-photos")
            await until(8) { !engine.isRunning("backup-photos") }
            model.tab = .runs
            await picture("11-stopped")

            // The script editor.
            model.selection = "renew-certs"
            model.tab = .script
            await until { self.model.currentDocument != nil }
            await picture("12-script")
            if let document = model.currentDocument {
                let saved = document.text
                document.text = saved.replacingOccurrences(of: "within 21 days", with: "within 30 days")
                await picture("13-script-edited")
                write("scripts/renew-certs.sh", saved + "# changed by another app\n", executable: true)
                await until { document.conflict == .changedOnDisk }
                await picture("14-script-changed-on-disk")
                document.useDiskVersion()
                write("scripts/renew-certs.sh", saved, executable: true)
                await until { document.text == saved }
                model.settings.editorAppearance = .dark
                model.showEditorSettings = true
                await picture("15-editor-settings")
                model.showEditorSettings = false
                model.settings.editorShowsLineNumbers = false
                model.settings.editorWrapsLines = true
                await picture("16-editor-dark-no-numbers")
                model.settings.editorShowsLineNumbers = true
                model.settings.editorWrapsLines = false
                model.settings.editorAppearance = .system
            }
            await popoverPicture("17-popover")

            // The same screens in the dark appearance.
            NSApp.appearance = NSAppearance(named: .darkAqua)
            model.selection = "check-disk"
            model.tab = .runs
            await picture("18-dark-runs")
            model.tab = .configuration
            await picture("19-dark-configuration")
            model.selection = "renew-certs"
            model.tab = .script
            await picture("20-dark-script")
            model.deleteCandidate = entry("renew-certs")
            await picture("21-dark-delete")
            model.deleteCandidate = nil
            await popoverPicture("22-dark-popover")
            NSApp.appearance = nil

            // No jobs at all.
            for id in engine.jobs.entries.map(\.id) {
                try? FileManager.default.removeItem(at: engine.jobs.fileURL(for: id))
            }
            await until { engine.jobs.entries.isEmpty }
            await picture("23-no-jobs")
            window.close()
        }

        /// Opens the menu bar popover the way a click does and takes its picture.
        func popoverPicture(_ name: String) async {
            await until { !self.menuBarButtons.isEmpty }
            // The popover's window is kept and shown again, so only count the windows visible now.
            let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            menuBarButtons.first?.performClick(nil)
            var popover: NSWindow?
            await until(4) {
                popover = NSApp.windows.first { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
                return popover != nil
            }
            guard let popover else {
                check("picture \(name)", false, "the popover did not open")
                return
            }
            await picture(name, of: popover)
            // A second click closes it, and leaves the icon ready to open it again.
            menuBarButtons.first?.performClick(nil)
            await until(2) { !popover.isVisible }
            if popover.isVisible { popover.close() }
            await pause(0.3)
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

        /// The read-only text view showing run output, and its scroll position.
        var outputScroll: NSScrollView? {
            (find(main?.contentView, { ($0 as? NSTextView)?.isEditable == false }) as? NSTextView)?.enclosingScrollView
        }

        func isAtBottom(_ scroll: NSScrollView) -> Bool {
            guard let document = scroll.documentView else { return false }
            return scroll.contentView.bounds.maxY >= document.frame.height - 4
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
            UserDefaults.standard.removePersistentDomain(forName: AppModel.sandboxDefaultsName)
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
            check("output arrives while it runs", early.contains("[3/80]") && !early.contains("Backup finished"), early)
            await picture("04-live-on-runs-tab")

            // Follow output: pinned to the end until the view is scrolled up.
            await until(8) { live.map { engine.runs.output(of: $0).contains("[20/80]") } ?? false }
            await pause(0.3)
            if let scroll = outputScroll {
                check("while following, the newest output is in view", isAtBottom(scroll) && scroll.contentView.bounds.minY > 0, "\(scroll.contentView.bounds)")
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                await pause(0.4)
                check("scrolling up turns Follow output off", !model.follow)
                await pause(0.8)
                check("and the view stays where it was put while output keeps arriving", scroll.contentView.bounds.minY < 2, "\(scroll.contentView.bounds)")
                model.follow = true
                await pause(0.5)
                check("turning Follow output back on jumps to the newest output", model.follow && isAtBottom(scroll), "\(model.follow) \(scroll.contentView.bounds)")
            } else {
                check("the output view was found", false)
            }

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
            check("the output so far was kept", after.map { engine.runs.output(of: $0).contains("[3/80]") } ?? false)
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

            // The time field: a new time in the control reaches the file once typing pauses.
            await pause(0.3)
            if let picker = find(main?.contentView, { $0 is NSDatePicker }) as? NSDatePicker {
                var zone = Calendar(identifier: .gregorian)
                zone.timeZone = picker.timeZone ?? .current
                let shown = zone.dateComponents([.hour, .minute], from: picker.dateValue)
                check("the time field shows the job's time", shown.hour == 9 && shown.minute == 30, "\(shown)")
                picker.dateValue = zone.date(bySettingHour: 14, minute: 5, second: 0, of: picker.dateValue) ?? picker.dateValue
                picker.sendAction(picker.action, to: picker.target)
                check("a time being typed is not written at once", fileText("check-disk").contains("at: \"09:30\""), fileText("check-disk"))
                await until(3) { self.fileText("check-disk").contains("at: \"14:05\"") }
                check("a new time in the time field is written to the YAML file", fileText("check-disk").hasSuffix("at: \"14:05\"\ndays: [mon, wed]\n"), fileText("check-disk"))
                write("jobs/check-disk.yaml", fileText("check-disk").replacingOccurrences(of: "14:05", with: "09:30"))
                await until { self.entry("check-disk")?.fileText.contains("09:30") == true }
                await pause(0.3)
                let back = zone.dateComponents([.hour, .minute], from: picker.dateValue)
                check("a time changed in the file shows in the time field", back.hour == 9 && back.minute == 30, "\(back)")
            } else {
                check("the time field was found", false)
            }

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

            // Which app "Open in editor" would hand files to (nothing is opened here).
            let scriptApp = ExternalEditor.application(for: home.appendingPathComponent("scripts/check-disk.sh"), preferred: nil)
            let terminals = ["com.apple.Terminal", "com.googlecode.iterm2"]
            check("an executable script would open in an editor, not a terminal", scriptApp.map { !terminals.contains(Bundle(url: $0)?.bundleIdentifier ?? "") } ?? false, "\(String(describing: scriptApp))")
            note("Open in editor would use: \(scriptApp.map { ExternalEditor.name(of: $0) } ?? "nothing") for scripts, \(ExternalEditor.application(for: engine.jobs.fileURL(for: "check-disk"), preferred: nil).map { ExternalEditor.name(of: $0) } ?? "nothing") for job files; \(ExternalEditor.candidates().count) editors offered in Settings.")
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
            await scriptEditor()
            await settings()
        }

        func mode(_ url: URL) -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }

        func scriptEditor() async {
            let engine = model.engine
            let file = home.appendingPathComponent("scripts/check-disk.sh")
            func onDisk() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "<missing>" }

            model.selection = "check-disk"
            model.tab = .script
            await until { self.model.currentDocument != nil }
            guard let document = model.currentDocument else {
                check("the Script tab opens the job's script", false)
                return
            }
            check("the Script tab opens the job's script", document.text.hasPrefix("#!/bin/bash") && !document.isDirty)
            await picture("16-script-tab")

            // Edit and save in the app.
            document.text += "echo \"edited in Scheduler\"\n"
            check("typing marks the script as edited", document.isDirty && document.canSave && document.canRevert)
            check("the file is untouched until Save", !onDisk().contains("edited in Scheduler"))
            await picture("17-script-edited")
            model.save(document)
            check("Save writes the file and keeps it executable", onDisk().hasSuffix("echo \"edited in Scheduler\"\n") && mode(file) == 0o755 && !document.isDirty, "\(String(mode(file), radix: 8))")
            model.runNow("check-disk")
            await until { !engine.isRunning("check-disk") }
            check("the next run uses the saved script", engine.runs.latest("check-disk").map { engine.runs.output(of: $0).contains("edited in Scheduler") } ?? false)

            // Changed outside with no unsaved edits: loads quietly.
            write("scripts/check-disk.sh", onDisk() + "# added in another editor\n", executable: true)
            let reloaded = await until { document.text.hasSuffix("# added in another editor\n") }
            check("an outside change loads quietly when there are no unsaved edits", reloaded && document.conflict == nil && !document.isDirty)

            // Changed outside with unsaved edits: the banner, then "Keep my edits".
            let mine = document.text + "# my unsaved edit\n"
            document.text = mine
            write("scripts/check-disk.sh", onDisk() + "# their change\n", executable: true)
            let asked = await until { document.conflict == .changedOnDisk }
            check("an outside change with unsaved edits raises the banner", asked && document.text == mine)
            check("Save and Revert wait for the choice", !document.canSave && !document.canRevert)
            await picture("18-script-changed-on-disk")
            document.keepMine()
            check("Keep my edits keeps them, still unsaved", document.conflict == nil && document.text == mine && document.isDirty && document.canSave)
            model.save(document)
            check("and the next Save replaces the version on disk", onDisk() == mine && !document.isDirty)

            // The same again, taking the version on disk.
            document.text = mine + "# another unsaved edit\n"
            let theirs = mine + "# their second change\n"
            write("scripts/check-disk.sh", theirs, executable: true)
            await until { document.conflict == .changedOnDisk }
            document.useDiskVersion()
            check("Use version on disk drops the edits and loads the file", document.conflict == nil && document.text == theirs && !document.isDirty)

            // The file goes missing.
            try? FileManager.default.removeItem(at: file)
            let missing = await until { document.conflict == .missing }
            check("a deleted script is reported, with its text kept", missing && document.text == theirs && document.canSave)
            await picture("19-script-missing")
            model.runNow("check-disk")
            await until { !engine.isRunning("check-disk") }
            let failed = engine.runs.latest("check-disk")
            check("a run with no script is recorded as failed", failed?.status == .failed && failed.map { engine.runs.output(of: $0).hasPrefix("Script not found") } == true)
            model.save(document)
            check("Save puts the script back, executable", onDisk() == theirs && mode(file) == 0o755 && document.conflict == nil)

            // Editor settings.
            model.settings.editorAppearance = .dark
            model.settings.editorWrapsLines = true
            model.settings.editorFontSize = 14
            model.settings.editorShowsLineNumbers = false
            await picture("20-editor-dark-wrapped-no-numbers")
            model.settings.editorAppearance = .system
            model.settings.editorWrapsLines = false
            model.settings.editorFontSize = 12
            model.settings.editorShowsLineNumbers = true

            model.selection = "heartbeat"
            await until { self.model.currentDocument?.url.lastPathComponent == "heartbeat.py" }
            await picture("21-python-script")

            // A path with no file yet: write the script in the app.
            if var job = entry("renew-certs")?.job {
                job.run = home.appendingPathComponent("scripts/brand-new.sh").path
                model.update(job)
            }
            model.selection = "renew-certs"
            await until { self.model.currentDocument?.url.lastPathComponent == "brand-new.sh" }
            if let fresh = model.currentDocument {
                check("a path with no file opens as an empty script", fresh.text.isEmpty && !fresh.exists && fresh.conflict == nil)
                fresh.text = "#!/bin/sh\necho made in Scheduler\n"
                model.save(fresh)
                model.runNow("renew-certs")
                await until { !engine.isRunning("renew-certs") }
                let run = engine.runs.latest("renew-certs")
                check("a script written in the app runs", run?.status == .succeeded && run.map { engine.runs.output(of: $0) } == "made in Scheduler\n", "\(String(describing: run))")
            } else {
                check("a path with no file opens as an empty script", false)
            }
        }

        func settings() async {
            // The gear's panel, opened the way the button does.
            model.selection = "check-disk"
            model.tab = .script
            await pause(0.4)
            let size = model.settings.editorFontSize
            model.showEditorSettings = true
            await picture("22-editor-settings-panel")
            // A setting changed from the card reaches the editor.
            model.settings.editorFontSize = size == 15 ? 14 : 15
            await pause(0.4)
            let editorFont = (find(main?.contentView, { ($0 as? NSTextView)?.isEditable == true }) as? NSTextView)?.font?.pointSize
            check("a font size picked in the editor settings reaches the editor", editorFont == model.settings.editorFontSize, "\(String(describing: editorFont))")
            model.settings.editorFontSize = size
            model.showEditorSettings = false
            await pause(0.4)

            // The Settings window's content, shown in a plain window for the picture.
            let host = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environment(model)))
            host.title = "Settings"
            host.makeKeyAndOrderFront(nil)
            await picture("23-settings-general", of: host)
            host.close()
            model.tab = .runs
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
