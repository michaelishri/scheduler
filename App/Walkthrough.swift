#if DEBUG
import AppKit
import SchedulerCore
import SchedulerMCP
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
        var warnedAboutPointer = false
        /// Where the real app's window was remembered to be. The window's place is kept with the app's
        /// own preferences, not the throwaway ones, so it is put back at the end.
        static let framePreference = "NSWindow Frame main"
        let rememberedFrame = UserDefaults.standard.string(forKey: Run.framePreference)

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
            echo '| Disk | Result |'
            echo '| --- | --- |'
            printf '| Startup | \\033[32mHealthy\\033[0m |\\n'
            echo "OK"

            """, executable: true)
            write("scripts/slow-backup.sh", """
            #!/bin/bash
            echo "Starting backup of 80 folders"
            seq 1 200
            for wait_step in {1..100}; do
              [ -f "\(scripts)/continue" ] && break
              sleep 0.1
            done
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
            func script(_ name: String, _ lines: [String], exit code: Int = 0) {
                let body = lines.map { $0.hasPrefix("sleep ") ? $0 : "echo \"\($0)\"" }.joined(separator: "\n")
                write("scripts/\(name).sh", "#!/bin/bash\n\(body)\n" + (code == 0 ? "" : "exit \(code)\n"), executable: true)
            }
            let dump = ["Dumping wiki… 18 MB", "Dumping chat… 212 MB", "Dumping photo index… 96 MB", "3 dumps written to /srv/dumps/2026-12-21", "Removed dumps older than 14 days"]
            let nas = ["Connecting to nas.example.test… ok", "Comparing /Volumes/Archive with /volume1/archive", "24 files to send (268 MB)", "Sent 268 MB in 2m 41s", "Remote snapshot 2026-12-21 created"]
            let prune = ["Reading the snapshot list from nas.example.test…", "error: connection refused", "Nothing was removed"]
            let proxy = ["Testing the configuration… ok", "Reloaded the proxy (4 sites)"]
            let build = ["Building 148 pages…", "148 pages built in 52s", "Wrote the site to ./public"]
            let links = ["Checking 2,310 links…", "1,200 checked", "2,310 links checked, none broken"]
            let publish = ["Uploading 37 changed files…", "Purged the cache for 37 paths", "Published to www.example.test"]
            let disk = ["Filesystem      Size   Used  Avail  Use%", "/dev/disk3s1   460Gi  312Gi  148Gi   68%", "/dev/disk5s2   1.8Ti  1.1Ti  700Gi   61%", "OK: all volumes under the 85% threshold"]
            let pull = ["site: already up to date", "dotfiles: 2 new commits", "notes: already up to date", "firmware: fetching…"]
            let caches = ["Removed 3.2 GB of build caches", "Removed 0.8 GB of old packages", "4.0 GB freed"]
            let photos = ["Mounting /Volumes/Archive… done", "rsync: 1,284 files checked, 24 to copy (268 MB)"]
                + (4801...4824).map { "copied 2026-12-20/IMG_\($0).HEIC" } + ["Verifying checksums… ok", "Snapshot 2026-12-21 written"]

            script("dump-databases", dump)
            script("sync-to-nas", nas)
            script("prune-backups", prune, exit: 1)
            script("reload-proxy", proxy)
            // The release steps take a moment each, so a run in order can be pictured part-way.
            script("build-site", [build[0], "sleep 2", build[1], build[2]])
            script("check-links", [links[0], "sleep 1", links[1], "sleep 600", links[2]])
            script("publish-site", publish)
            script("clean-caches", caches)
            script("pull-repos", pull + ["sleep 600"])
            write("scripts/backup-photos.sh", """
            #!/bin/bash
            # Copy new photos to the archive disk and record a snapshot.
            echo "Mounting /Volumes/Archive… done"
            echo "rsync: 1,284 files checked, 24 to copy (268 MB)"
            for i in $(seq 4801 4824); do
              echo "copied 2026-12-20/IMG_$i.HEIC"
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
            // The three commands this script calls are stand-ins kept beside it, so it can be shown mid-run.
            write("scripts/renew-certs.sh", """
            #!/bin/bash
            # Renew any certificate that expires within 21 days.
            set -euo pipefail
            PATH="$(dirname "$0")/tools:$PATH"

            DOMAINS="example.test files.example.test api.example.test"

            echo "Checking 3 certificates…"
            for domain in $DOMAINS; do
                days=$(cert-days-left "$domain")
                if [ "$days" -gt 21 ]; then
                    echo "$domain: $days days left, skipping"
                else
                    echo "$domain: $days days left, renewing…"
                    renew-cert "$domain"
                    echo "$domain: renewed, valid for 90 days"
                fi
            done
            reload-web-server
            echo "Reloaded web server"

            """, executable: true)
            write("scripts/tools/cert-days-left", "#!/bin/bash\ncase \"$1\" in example.test) echo 61;; files.example.test) echo 44;; *) echo 12;; esac\n", executable: true)
            write("scripts/tools/renew-cert", "#!/bin/bash\necho \"Waiting for the DNS record to appear…\"\nsleep 600\n", executable: true)
            write("scripts/tools/reload-web-server", "#!/bin/bash\ntrue\n", executable: true)

            func member(_ name: String, _ file: String, _ schedule: String = "") -> String {
                "  - name: \(name)\n    run: \(scripts)/\(file).sh\n" + schedule.split(separator: "\n").map { "    \($0)\n" }.joined()
            }
            write("jobs/nightly-backup.yaml", "name: Nightly backup\njobs:\n"
                + member("Dump databases", "dump-databases", "at: \"01:30\"")
                + member("Back up photos", "backup-photos", "at: \"02:00\"")
                + member("Sync to NAS", "sync-to-nas", "at: \"02:30\"")
                + member("Prune old backups", "prune-backups", "at: \"03:00\""))
            write("jobs/certificates.yaml", "name: Certificates\njobs:\n"
                + member("Renew certificates", "renew-certs", "at: \"09:30\"\ndays: [mon]")
                + member("Reload proxy", "reload-proxy", "at: \"09:45\"\ndays: [mon]"))
            write("jobs/website-release.yaml", "name: Website release\njobs:\n"
                + member("Build site", "build-site") + member("Check links", "check-links") + member("Publish", "publish-site"))
            write("jobs/check-disk.yaml", "name: Check disk space\nrun: \(scripts)/check-disk.sh\nevery: 15m\n")
            write("jobs/pull-repos.yaml", "name: Pull repositories\nrun: \(scripts)/pull-repos.sh\nevery: 30m\n")
            write("jobs/clean-caches.yaml", "name: Clean caches\nrun: \(scripts)/clean-caches.sh\n")

            // Five earlier runs of each job, as the design shows them.
            let store = RunStore(root: model.engine.runs.root)
            let calendar = Calendar.current
            let now = Date()
            func text(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }
            func add(_ job: String, _ start: Date, _ seconds: Double, _ output: [String], failed: Bool = false, trigger: RunTrigger = .schedule) {
                let run = store.begin(jobID: job, trigger: trigger, at: start)
                store.append(run.id, text: text(output))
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
            /// Days on which something was started by hand, oldest first.
            func byHand(_ daysAgo: [Int], hour: Int, minute: Int) -> [Date] {
                daysAgo.sorted(by: >).compactMap { ago in
                    calendar.date(byAdding: .day, value: -ago, to: now).flatMap { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: $0) }
                }
            }
            func each(_ starts: [Date], _ seconds: [Double], _ body: (Date, Double, Bool) -> Void) {
                for (index, start) in starts.enumerated() {
                    // Listed newest first in the design; written oldest first here.
                    body(start, seconds[min(starts.count - 1 - index, seconds.count - 1)], index == starts.count - 1)
                }
            }
            each(lastDays(hour: 1, minute: 30, count: 5), [41, 39, 44, 40, 42]) { start, seconds, _ in add("nightly-backup/dump-databases", start, seconds, dump) }
            each(lastDays(hour: 2, minute: 0, count: 5), [372, 358, 391, 364, 430]) { start, seconds, _ in add("nightly-backup/back-up-photos", start, seconds, photos) }
            each(lastDays(hour: 2, minute: 30, count: 5), [182, 169, 195, 178, 187]) { start, seconds, _ in add("nightly-backup/sync-to-nas", start, seconds, nas) }
            each(lastDays(hour: 3, minute: 0, count: 5), [2, 18, 17, 19, 18]) { start, seconds, latest in
                add("nightly-backup/prune-old-backups", start, seconds, latest ? prune : ["Reading the snapshot list from nas.example.test…", "Removed 2 snapshots older than 30 days"], failed: latest)
            }
            let renewed = ["Checking 3 certificates…", "example.test: 68 days left, skipping", "files.example.test: 51 days left, skipping", "api.example.test: 30 days left, skipping", "Reloaded web server"]
            each(lastDays(hour: 9, minute: 30, count: 4, weekday: 2), [123, 4, 131, 5]) { start, seconds, _ in add("certificates/renew-certificates", start, seconds, renewed) }
            each(lastDays(hour: 9, minute: 45, count: 5, weekday: 2), [1, 1, 1, 2, 1]) { start, seconds, _ in add("certificates/reload-proxy", start, seconds, proxy) }
            let releases = [3, 10, 17, 24, 31]
            each(byHand(releases, hour: 16, minute: 12), [52, 49, 55, 51, 50]) { start, seconds, _ in add("website-release/build-site", start, seconds, build, trigger: .group) }
            each(byHand(releases, hour: 16, minute: 13), [38, 36, 41, 37, 39]) { start, seconds, _ in add("website-release/check-links", start, seconds, links, trigger: .group) }
            each(byHand(releases, hour: 16, minute: 14), [21, 19, 22, 20, 21]) { start, seconds, _ in add("website-release/publish", start, seconds, publish, trigger: .group) }
            each(lastSlots(every: 15, count: 5), [2, 2, 1, 2, 2]) { start, seconds, _ in add("check-disk", start, seconds, disk) }
            each(Array(lastSlots(every: 30, count: 5).dropLast()), [9, 8, 11, 8]) { start, seconds, _ in add("pull-repos", start, seconds, Array(pull.dropLast()) + ["firmware: already up to date"]) }
            each(byHand([5, 20, 33, 47, 62], hour: 18, minute: 20), [14, 12, 15, 13, 12]) { start, seconds, _ in add("clean-caches", start, seconds, caches, trigger: .manual) }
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

            let backup = "nightly-backup", certificates = "certificates", release = "website-release"
            let renew = "certificates/renew-certificates", pull = "pull-repos", links = "website-release/check-links"
            func fold(_ groups: String...) { model.settings.collapsedGroups = Set(groups) }
            func printed(_ id: String, _ text: String) -> Bool {
                engine.runs.latest(id).map { engine.runs.output(of: $0).contains(text) } ?? false
            }

            // Two jobs part-way through a run on their schedule, as the design shows.
            for id in [renew, pull] {
                if let job = entry(id)?.job { _ = engine.runner.start(job, trigger: .schedule) }
            }
            await until(10) { printed(renew, "Waiting for the DNS record") && printed(pull, "firmware") }

            // The sidebar's two lists.
            model.selection = renew
            model.tab = .runs
            fold(backup, release)
            await picture("01-groups-job-in-a-group")
            model.sidebar = .activity
            await picture("02-activity")
            model.sidebar = .groups

            // A group's page.
            model.groupSelection = backup
            fold(certificates, release)
            await picture("03-group-page")

            // A job being dragged to another place in its group, held part-way and then put back.
            await drag("row:nightly-backup/sync-to-nas", down: -GroupMembers.pitch * 1.3, release: 0, picture: "04-reorder-in-the-sidebar")
            await drag("grip:nightly-backup/dump-databases", down: GroupJobList.pitch * 1.8, release: 0, picture: "05-reorder-on-the-group-page")
            check("putting a dragged job back where it was changes nothing", engine.jobs.group(backup)?.jobIDs.first == "nightly-backup/dump-databases" && engine.jobs.group(backup)?.jobIDs.count == 4)

            // A group of jobs with no schedule, then part-way through a run in order.
            model.groupSelection = release
            fold(backup, certificates)
            await picture("06-group-of-manual-jobs")
            model.runGroup(release)
            await until(15) { engine.groupRuns[release]?.current == links && printed(links, "1,200 checked") }
            await picture("07-group-running-in-order")
            model.selection = links
            await picture("08-job-started-by-its-group")
            model.sidebar = .activity
            await picture("09-activity-three-running")
            model.sidebar = .groups
            await popoverPicture("10-popover-running")
            model.stopGroup(release)
            await until(8) { !engine.isRunningGroup(release) && !engine.isRunning(links) }
            model.groupSelection = release
            fold(backup, certificates)
            await picture("11-group-stopped")

            // A job with no schedule.
            model.selection = "clean-caches"
            model.tab = .runs
            fold(backup, certificates, release)
            await picture("12-manual-job")
            model.tab = .configuration
            await picture("13-configuration-manual")
            model.selection = "check-disk"
            await picture("14-configuration-every")
            model.selection = renew
            fold(backup, release)
            await picture("15-configuration-at")
            model.tab = .output
            await picture("16-output-live")

            // A file with a mistake in it: a job's own, then a group's.
            let good = fileText("check-disk")
            write("jobs/check-disk.yaml", good.replacingOccurrences(of: "every:", with: "evry:"))
            await until { self.entry("check-disk")?.error != nil }
            model.selection = "check-disk"
            model.tab = .configuration
            await picture("17-file-error")
            model.tab = .runs
            await picture("18-file-error-runs")
            model.restoreLastValid("check-disk")
            await until { self.entry("check-disk")?.error == nil }
            let goodGroup = fileText(backup)
            write("jobs/nightly-backup.yaml", goodGroup.replacingOccurrences(of: "    at: \"02:30\"", with: "    att: \"02:30\""))
            await until { engine.jobs.group(backup)?.error != nil }
            model.groupSelection = backup
            fold(certificates, release)
            await picture("19-group-file-error")
            model.restoreLastValid(backup)
            await until { engine.jobs.group(backup)?.error == nil }

            // The questions.
            model.selection = "clean-caches"
            model.tab = .configuration
            fold(backup, certificates, release)
            model.deleteCandidate = entry("clean-caches")
            await picture("20-delete-job")
            model.deleteCandidate = nil
            model.selection = "nightly-backup/prune-old-backups"
            fold(certificates, release)
            model.deleteCandidate = entry("nightly-backup/prune-old-backups")
            await picture("21-delete-job-in-a-group")
            model.deleteCandidate = nil
            model.groupSelection = backup
            model.deleteGroupCandidate = engine.jobs.group(backup)
            await picture("22-delete-group")
            model.deleteGroupCandidate = nil
            model.askForNewGroup()
            await picture("23-new-group")
            model.namePrompt = nil

            // The script editor.
            model.selection = renew
            model.tab = .script
            fold(backup, release)
            await until { self.model.currentDocument != nil }
            await picture("24-script")
            if let document = model.currentDocument {
                let saved = document.text
                document.text = saved.replacingOccurrences(of: "within 21 days", with: "within 30 days")
                await picture("25-script-edited")
                document.text = saved
            }
            model.tab = .runs
            await popoverPicture("26-popover")

            // The same screens in the dark appearance.
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await picture("27-dark-job-in-a-group")
            model.sidebar = .activity
            await picture("28-dark-activity")
            model.sidebar = .groups
            model.groupSelection = backup
            fold(certificates, release)
            await picture("29-dark-group-page")
            await drag("row:nightly-backup/sync-to-nas", down: -GroupMembers.pitch * 1.3, release: 0, picture: "30-dark-reorder")
            model.selection = "clean-caches"
            model.tab = .configuration
            await picture("31-dark-configuration-manual")
            model.deleteGroupCandidate = engine.jobs.group(backup)
            await picture("32-dark-delete-group")
            model.deleteGroupCandidate = nil
            await popoverPicture("33-dark-popover")
            NSApp.appearance = nil

            // The sidebar at its narrowest, then at its widest in the smallest window, where the main
            // pane is at its narrowest too.
            model.groupSelection = backup
            fold(certificates, release)
            model.settings.sidebarWidth = AppSettings.minSidebarWidth
            await picture("35-sidebar-narrowest")
            let designed = window.frame
            window.setFrame(NSRect(x: designed.minX, y: designed.minY, width: 880, height: 600), display: true)
            model.settings.sidebarWidth = 400
            await pause(0.4)
            await picture("36-smallest-window-group-page")
            model.selection = renew
            model.tab = .runs
            fold(backup, release)
            await picture("37-smallest-window-runs")
            model.tab = .output
            await picture("38-smallest-window-output")
            model.tab = .script
            await until { self.model.currentDocument != nil }
            await picture("39-smallest-window-script")
            model.tab = .configuration
            await picture("40-smallest-window-configuration")
            model.tab = .runs
            window.setFrame(designed, display: true)
            model.settings.sidebarWidth = AppSettings.defaultSidebarWidth
            await pause(0.4)

            // A group run all together, part-way: one job done, the others still going.
            model.groupSelection = release
            fold(backup, certificates)
            model.runGroup(release, mode: .together)
            let last = engine.jobs.group(release)?.jobIDs.last ?? ""
            await until(15) { engine.runs.latest(last)?.status == .succeeded && printed(links, "1,200 checked") }
            await picture("41-group-running-together")
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await picture("42-dark-group-running-together")
            NSApp.appearance = nil
            model.stopGroup(release)
            await until(8) { !engine.isRunningGroup(release) && !engine.isRunning(links) }

            // The MCP pane of the Settings window, off and then listening.
            await settingsPicture("43-settings-mcp-off")
            model.settings.mcpPort = answers("127.0.0.1", AppSettings.defaultMCPPort) ? sparePort() : AppSettings.defaultMCPPort
            model.settings.mcpEnabled = true
            model.applyMCPSettings()
            await model.mcp.settled()
            check("MCP started for its picture", model.mcp.state == .listening(port: model.settings.mcpPort), "\(model.mcp.state)")
            await settingsPicture("44-settings-mcp-on")
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await settingsPicture("45-dark-settings-mcp-on")
            NSApp.appearance = nil
            await settingsPicture("46-settings-mcp-over-http", route: .http)
            model.settings.mcpEnabled = false
            model.applyMCPSettings()
            await model.mcp.settled()

            // No jobs at all.
            engine.shutdown()
            for name in (try? FileManager.default.contentsOfDirectory(atPath: engine.jobs.directory.path)) ?? [] {
                try? FileManager.default.removeItem(at: engine.jobs.directory.appendingPathComponent(name))
            }
            engine.jobs.reload()
            await until { engine.jobs.entries.isEmpty && engine.jobs.groups.isEmpty }
            await picture("34-no-jobs")
            window.close()
        }

        // MARK: The mouse

        /// An AppKit view named by `RowHandle`: "row:<job id>" in the sidebar, "grip:<job id>" on a group's page.
        func handle(_ name: String) -> NSView? {
            let named = handles(name)
            // A view of that name may linger from an earlier screen: take the one that is on show.
            let shown = named.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 1 && $0.bounds.height > 1 }
            return shown.first { takesClicks($0) } ?? shown.last ?? named.last
        }

        func handles(_ name: String) -> [NSView] {
            var found: [NSView] = []
            func look(_ view: NSView) {
                if view.identifier?.rawValue == name { found.append(view) }
                view.subviews.forEach(look)
            }
            main?.contentView.map(look)
            return found
        }

        /// The view a click at `point` in the window lands on.
        func target(at point: NSPoint) -> NSView? {
            guard let content = main?.contentView else { return nil }
            return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        }

        /// Whether a click in the middle of `view` lands on it.
        func takesClicks(_ view: NSView) -> Bool {
            guard let hit = target(at: centre(of: view)) else { return false }
            return hit === view || hit.isDescendant(of: view)
        }

        /// What is known about a handle, for the detail of a check that failed.
        func about(_ name: String) -> String {
            let named = handles(name)
            let each = named.map { view -> String in
                let box = view.convert(view.bounds, to: nil)
                let hit = target(at: NSPoint(x: box.midX, y: box.midY))
                var chain: [String] = []
                var up: NSView? = hit
                while let here = up, chain.count < 6 {
                    let frame = here.convert(here.bounds, to: nil)
                    let place = here.superview?.subviews.firstIndex(of: here).map { "#\($0) of \(here.superview?.subviews.count ?? 0)" } ?? ""
                    chain.append("\(type(of: here)) \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)) \(place)")
                    up = here.superview
                }
                let mine = view.superview?.subviews.firstIndex(of: view).map { "#\($0) of \(view.superview?.subviews.count ?? 0) in \(type(of: view.superview!))" } ?? ""
                return "\(Int(box.minX)),\(Int(box.minY)) \(Int(box.width))x\(Int(box.height)) \(mine) hidden=\(view.isHiddenOrHasHiddenAncestor) click lands on \(hit === view ? "itself" : chain.joined(separator: " < "))"
            }
            return "\(named.count) view(s) named \(name): \(each.joined(separator: " | ")); \(standing)"
        }

        /// Hands the window a mouse event, as the system does for a real one. Nothing outside the app is touched.
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, clicks: Int = 1) {
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                pressure: type == .leftMouseUp || type == .rightMouseUp ? 0 : 1
            )
            if let event { window.sendEvent(event) }
        }

        func centre(of view: NSView) -> NSPoint {
            let box = view.convert(view.bounds, to: nil)
            return NSPoint(x: box.midX, y: box.midY)
        }

        /// Presses on a handle, moves the pointer `down` points (and `right`) in steps, optionally takes a
        /// picture there, then lets go `release` points down from the start (the same place as `down`
        /// unless said otherwise).
        @discardableResult
        func drag(_ name: String, down: CGFloat = 0, right: CGFloat = 0, release: CGFloat? = nil, picture: String? = nil) async -> Bool {
            guard let window = main, let view = handle(name) else {
                check("the handle \(name) was found", false)
                return false
            }
            await front()
            let start = centre(of: view)
            mouse(.leftMouseDown, start, in: window)
            for step in 1...6 {
                let part = CGFloat(step) / 6
                mouse(.leftMouseDragged, NSPoint(x: start.x + right * part, y: start.y - down * part), in: window)
                await pause(0.03)
            }
            if let picture { await self.picture(picture) }
            let end = release ?? down
            if end != down { mouse(.leftMouseDragged, NSPoint(x: start.x + right, y: start.y - end), in: window) }
            mouse(.leftMouseUp, NSPoint(x: start.x + right, y: start.y - end), in: window)
            await pause(0.3)
            return true
        }

        /// Brings the window to the front, where a click is taken as a click and not as a request to
        /// come forward. Says whether it got there: it may not while someone is busy in another app.
        @discardableResult
        func front() async -> Bool {
            guard let window = main else { return false }
            clearOfPointer()
            // The gallery stays in the background, and only presses handles that take a click there too.
            if Walkthrough.galleryOutput != nil { return true }
            if !NSApp.isActive { NSApp.activate() }
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            return await until(1.5) { NSApp.isActive && window.isKeyWindow }
        }

        /// Moves the window out from under the real pointer.
        ///
        /// SwiftUI works out what a click lands on partly from where the pointer really is. The clicks
        /// made here are only handed to the window, with the real pointer left alone, so while that
        /// rests over the window a click on a button or a grip in the main pane lands on nothing.
        func clearOfPointer() {
            guard let window = main, let screen = window.screen ?? NSScreen.main else { return }
            let pointer = NSEvent.mouseLocation
            var frame = window.frame
            guard frame.insetBy(dx: -24, dy: -24).contains(pointer) else { return }
            let room = screen.visibleFrame
            if pointer.x + 48 + frame.width <= room.maxX {
                frame.origin.x = pointer.x + 48
            } else if pointer.x - 48 - frame.width >= room.minX {
                frame.origin.x = pointer.x - 48 - frame.width
            } else if pointer.y - 48 - frame.height >= room.minY {
                frame.origin.y = pointer.y - 48 - frame.height
            } else if pointer.y + 48 + frame.height <= room.maxY {
                frame.origin.y = pointer.y + 48
            } else {
                if !warnedAboutPointer { note("The pointer is over the window and the screen has no room to move the window clear of it: checks that click in the main pane may fail. Move the pointer off the window and run again.") }
                warnedAboutPointer = true
                return
            }
            window.setFrame(frame, display: true)
        }

        /// Where the app and its window stand, for the detail of a check that failed.
        var standing: String {
            "app in front: \(NSApp.isActive), window key: \(main?.isKeyWindow == true), window visible on screen: \(main?.occlusionState.contains(.visible) == true), pointer over it: \(main?.frame.contains(NSEvent.mouseLocation) == true)"
        }

        /// Two quick presses on a handle.
        func doubleClick(_ name: String) async {
            guard let window = main, let view = handle(name) else {
                check("the handle \(name) was found", false)
                return
            }
            await front()
            let point = centre(of: view)
            for clicks in 1...2 {
                mouse(.leftMouseDown, point, in: window, clicks: clicks)
                mouse(.leftMouseUp, point, in: window, clicks: clicks)
            }
            await pause(0.3)
        }

        final class MenuProbe: @unchecked Sendable {
            var titles: [String]?
            var menu: NSMenu?
            var pictured = false
        }

        /// Right-clicks a handle and reports the menu that opens, closing it again at once.
        func menu(rightClicking name: String) async -> [String]? {
            guard let view = handle(name) else { return nil }
            return await menu(at: centre(of: view), right: true)
        }

        /// Clicks the arrow of a split button and reports the menu that opens, closing it again at once.
        func menu(arrowOf name: String, picture: String? = nil) async -> [String]? {
            guard let view = handle(name) else { return nil }
            let box = view.convert(view.bounds, to: nil)
            return await menu(at: NSPoint(x: box.maxX - 14, y: box.midY), right: false, picture: picture)
        }

        /// A picture of a window with the app's other windows that are open over it, such as a menu.
        /// Taken at once, because it is called from inside the menu's own event loop.
        func snapshot(_ name: String, of window: NSWindow, with others: [NSWindow]) {
            guard let base = screenshot(window), base.width > 16 else { return }
            let scale = CGFloat(base.width) / window.frame.width
            guard let context = CGContext(
                data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: base.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
            for other in others {
                guard let image = screenshot(other) else { continue }
                let x = (other.frame.minX - window.frame.minX) * scale, y = (other.frame.minY - window.frame.minY) * scale
                context.draw(image, in: CGRect(x: x, y: y, width: CGFloat(image.width), height: CGFloat(image.height)))
            }
            guard let image = context.makeImage() else { return }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try? data?.write(to: output.appendingPathComponent(name + ".png"))
        }

        /// Presses at a point in the window and reports the menu that opens, closing it again at once.
        ///
        /// An open menu runs its own event loop, inside which nothing queued for the main thread runs.
        /// A timer does, so the menu is closed from one, set before the click is sent.
        func menu(at point: NSPoint, right: Bool, picture: String? = nil) async -> [String]? {
            guard let window = main else { return nil }
            await front()
            let probe = MenuProbe()
            let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                // Menus are tracked on the main thread, which is where this is called.
                nonisolated(unsafe) let object = note.object
                MainActor.assumeIsolated {
                    guard let menu = object as? NSMenu else { return }
                    probe.menu = menu
                    probe.titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
                }
            }
            let number = window.windowNumber
            let close = Timer(timeInterval: 0.4, repeats: true) { timer in
                MainActor.assumeIsolated {
                    // A left click's menu may open a moment after the click: wait for it.
                    if !right, probe.menu == nil { return }
                    if let picture, !probe.pictured, probe.menu != nil {
                        probe.pictured = true
                        let opened = NSApp.windows.filter { $0.isVisible && $0 !== window && !before.contains(ObjectIdentifier($0)) }
                        self.snapshot(picture, of: window, with: opened)
                        if opened.isEmpty { self.note("The menu's own window could not be pictured for \(picture).") }
                    }
                    probe.menu?.cancelTrackingWithoutAnimation()
                    // And the Escape key, in case the menu was not the one reported.
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        let key = NSEvent.keyEvent(
                            with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: number, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
                        )
                        if let key { NSApp.postEvent(key, atStart: false) }
                    }
                }
            }
            RunLoop.main.add(close, forMode: .common)
            if right {
                // Returns when the menu has closed.
                mouse(.rightMouseDown, point, in: window)
                close.invalidate()
                mouse(.rightMouseUp, point, in: window)
            } else {
                mouse(.leftMouseDown, point, in: window)
                mouse(.leftMouseUp, point, in: window)
                // The button may open its menu on a later turn of the event loop.
                await until(3) { probe.titles != nil }
                await pause(0.5)
                close.invalidate()
            }
            NotificationCenter.default.removeObserver(token)
            await pause(0.4)
            return probe.titles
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

        // The saved string can be correct while TextKit wraps every character separately.
        func checkOutputLine(_ sample: String, run: RunRecord) async {
            let displayed = await until(2) {
                guard let scroll = self.outputScroll, let view = scroll.documentView as? NSTextView,
                      let layout = view.layoutManager, let container = view.textContainer else { return false }
                let chars = (view.string as NSString).range(of: sample)
                guard chars.location != NSNotFound else { return false }
                layout.ensureLayout(for: container)
                let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
                var line = NSRange()
                let rect = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &line)
                let available = scroll.contentView.bounds.width - 2 * view.textContainerInset.width
                return abs(rect.width - available) < 1 && NSMaxRange(line) >= NSMaxRange(glyphs)
            }
            check("\(model.tab) keeps \(run.jobID)’s selected output at the panel width",
                  displayed && model.shownRun(of: run.jobID)?.id == run.id)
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
            if let rememberedFrame {
                UserDefaults.standard.set(rememberedFrame, forKey: Self.framePreference)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.framePreference)
            }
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

            model.showFilters()
            model.query = "CERT"
            model.statusFilter = .paused
            check("search combines with status", engine.jobs.entries.filter { model.matches($0) }.map(\.id) == ["renew-certs"])
            await picture("filter-paused")
            model.filterExpanded = false
            check("hiding filters keeps both criteria", model.activeFilterCount == 2)
            await picture("filter-collapsed")
            model.showFilters()
            model.sidebar = .activity
            model.statusFilter = .running
            check("activity keeps search and can have no matches", !engine.jobs.entries.contains { model.matches($0) })
            await picture("filter-empty")
            model.clearFilters()
            check("clearing closes the filter footer", !model.filterExpanded && !model.filtering)
            model.sidebar = .groups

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

            model.tab = .output
            await pause(0.4)
            if let disk { await checkOutputLine("Startup disk is", run: disk) }
            if let view = outputScroll?.documentView as? NSTextView {
                check("the table is rendered and the following line survives", view.string.contains("└") && view.string.contains("Healthy") && view.string.contains("OK") && !view.string.contains("\u{1b}"))
                LogView.find(.showFindInterface)
                await pause(0.3)
                check("Find opens on Output", outputScroll?.isFindBarVisible == true)
                await picture("02-output-find")
                LogView.find(.hideFindInterface)
            } else { check("Output tab is visible", false) }
            model.tab = .runs

            if let disk {
                await pause(0.2)
                await checkOutputLine("Startup disk is", run: disk)
            }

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
            model.tab = .configuration
            model.runNow("slow-backup")
            await until { engine.runs.latest("slow-backup").map { engine.runs.output(of: $0).contains("200") } == true }
            for tab in [DetailTab.runs, .output] {
                model.tab = tab
                await pause(0.25)
                check("opening silent live output follows on \(tab)", model.follow && outputScroll.map { isAtBottom($0) && $0.contentView.bounds.minY > 0 } == true)
            }
            write("scripts/continue", "ready")
            model.tab = .runs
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
            if let after {
                for tab in [DetailTab.runs, .configuration, .runs, .output, .script, .output, .runs] {
                    model.tab = tab
                    await pause(0.2)
                    if tab == .runs || tab == .output {
                        await checkOutputLine("Starting backup of 80 folders", run: after)
                    }
                }
            }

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
                await until { self.entry("check-disk")?.job.schedule == .at(TimeOfDay(hour: 9, minute: 30)!, days: [.mon, .wed]) }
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
            check("New job creates a file and opens Configuration", model.selection == "SCH-1" && model.tab == .configuration && fileText("SCH-1") == "name: New job\nrun: \"\"\nevery: 60m\n", fileText("SCH-1"))
            check("a job with no script is not scheduled", engine.scheduler.nextRuns["SCH-1"] == nil)
            if var job = entry("SCH-1")?.job {
                job.arguments = ["--verbose", "two words"]
                model.update(job)
            }
            check("arguments are written to the job's file as a list", fileText("SCH-1") == "name: New job\nrun: \"\"\nargs: [--verbose, two words]\nevery: 60m\n", fileText("SCH-1"))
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
            if let created = entry("SCH-1") { model.delete(created) }
            let inTrash = trashed.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            check("Delete moves the job file to the Trash", entry("SCH-1") == nil && inTrash && !FileManager.default.fileExists(atPath: engine.jobs.fileURL(for: "SCH-1").path), "\(String(describing: trashed))")
            check("and selects a neighbouring job", model.selection != nil && model.selection != "SCH-1", "\(String(describing: model.selection))")
            if let trashed {
                // Tidy up: this file was made by the walkthrough.
                let removed = (try? FileManager.default.removeItem(at: trashed)) != nil
                note(removed ? "Removed the walkthrough's file from the Trash again." : "Left in the Trash: \(trashed.path)")
            }
            await picture("14-after-delete")

            await groups()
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

        // MARK: Groups

        func groups() async {
            let engine = model.engine
            let scripts = home.appendingPathComponent("scripts").path
            let log = home.appendingPathComponent("order.log")
            let group = "website-release"
            /// A script that adds its name to a shared list, then ends as told.
            func step(_ name: String, exit code: Int = 0, sleep seconds: Double = 0) -> String {
                write("scripts/\(name).sh", "#!/bin/sh\necho \(name) >> '\(log.path)'\necho \"\(name) started\"\nsleep \(seconds)\nexit \(code)\n", executable: true)
                return "\(scripts)/\(name).sh"
            }
            func order() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
            func names() -> [String] { engine.jobs.entries(in: group).map(\.job.name) }
            func ids() -> [String] { engine.jobs.group(group)?.jobIDs ?? [] }
            func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path) }

            // A new group, named in the card that "New group…" opens.
            model.askForNewGroup()
            await picture("24-new-group")
            model.namePrompt?.text = "  "
            model.commitNamePrompt()
            check("an empty name is not accepted", model.namePrompt != nil && engine.jobs.groups.isEmpty)
            model.namePrompt?.text = "Website release"
            model.commitNamePrompt()
            check("New group makes a file of its own and shows the group", model.groupSelection == group && fileText(group) == "name: Website release\njobs: []\n", fileText(group))
            await picture("25-empty-group")

            // Three jobs in it.
            for (name, path) in [("Build site", step("build")), ("Check links", step("check", sleep: 1.5)), ("Publish", step("publish"))] {
                model.newJob(in: group)
                if var job = model.selectedEntry?.job {
                    job.name = name
                    job.run = path
                    model.update(job)
                }
            }
            let made = ids()
            check("jobs made in a group are kept in its file, in order, with no schedule", names() == ["Build site", "Check links", "Publish"] && engine.jobs.entries(in: group).allSatisfy { $0.job.isManual } && !exists("jobs/SCH-2.yaml"), fileText(group))
            check("a job keeps its id when it is renamed, so the file records it", made == ["\(group)/SCH-2", "\(group)/SCH-3", "\(group)/SCH-4"] && fileText(group).contains("  - id: SCH-2\n    name: Build site\n"), "\(made)")
            check("a job with no schedule is never timed and never shows as paused", made.allSatisfy { engine.scheduler.nextRuns[$0] == nil && engine.status(of: $0) == .new })
            check("picking a job in a group shows where it is", model.selection == made.last && model.isExpanded(group))
            model.tab = .configuration
            await picture("26-job-in-group-configuration")
            model.groupSelection = group
            await picture("27-group-page")

            // Run all in order.
            model.runGroup(group)
            await until(8) { engine.groupRuns[group]?.current == made[1] && engine.isRunning(made[1]) && order().count == 2 }
            check("Run all in order starts the first job and, when it ends, the second", order() == ["build", "check"] && !engine.isRunning(made[2]), "\(order())")
            await picture("28-group-running-in-order")
            let finished = await until(10) { !engine.isRunningGroup(group) }
            check("every job ran once, top to bottom", finished && order() == ["build", "check", "publish"], "\(order())")
            check("each run is recorded as started by the group", made.allSatisfy { engine.runs.runs[$0]?.count == 1 && engine.runs.latest($0)?.trigger == .group && engine.runs.latest($0)?.status == .succeeded })
            await picture("29-group-finished")
            model.selection = made[0]
            model.tab = .runs
            await picture("30-run-started-by-the-group")

            // The sidebar's other list.
            model.sidebar = .activity
            let latest = Activity.items(engine).first
            check("Activity lists the job that ran last first", latest?.entry.id == made[2] && latest?.bucket == .today, "\(String(describing: latest?.entry.id))")
            await picture("31-activity")
            model.sidebar = .groups

            // Reordering: by the model, then by dragging with the mouse.
            model.reorder(group, from: 2, to: 0)
            check("a new order is written to the group's file", names() == ["Publish", "Build site", "Check links"] && fileText(group).hasPrefix("name: Website release\njobs:\n  - id: SCH-4\n    name: Publish\n"), fileText(group))
            model.reorder(group, from: 0, to: 2)
            model.groupSelection = group
            await pause(0.4)
            await front()
            let frame = main?.frame
            let gripped = await drag("grip:\(made[0])", down: GroupJobList.pitch * 1.2, picture: "32-dragging-on-the-group-page")
            check("dragging a job by its grip on the group page moves it down one place", gripped && names() == ["Check links", "Build site", "Publish"], "\(names()); \(about("grip:\(made[0])"))")
            let rowed = await drag("row:\(made[2])", down: -GroupMembers.pitch * 2.1, picture: "33-dragging-in-the-sidebar")
            check("dragging a job in the sidebar moves it up two places", rowed && names() == ["Publish", "Check links", "Build site"], "\(names())")
            check("and neither drag moved the window", main?.frame == frame, "\(String(describing: main?.frame))")
            let short = await drag("row:\(made[0])", down: 3)
            check("a press that barely moves is not a drag", short && names() == ["Publish", "Check links", "Build site"])

            // A plain click on a job in a group still picks it, and a right-click still opens its menu.
            if let window = main, let row = handle("row:\(made[1])") {
                let point = centre(of: row)
                mouse(.leftMouseDown, point, in: window)
                mouse(.leftMouseUp, point, in: window)
                await pause(0.2)
                check("clicking a job in a group selects it", model.selection == made[1], "\(String(describing: model.selection))")
            } else {
                check("the job's row was found", false)
            }
            let menu = await menu(rightClicking: "row:\(made[1])")
            check("right-clicking a job in a group opens its menu", menu == ["Run now", "-", "Reveal script in Finder", "Open script in editor", "-", "Move to group", "Remove from group", "-", "Rename…", "Delete…"], "\(String(describing: menu))")

            // A failure ends a run in order. The order is now Publish, Check links, Build site.
            _ = step("check", exit: 2)
            try? FileManager.default.removeItem(at: log)
            model.runGroup(group)
            let failedRun = await until(10) { !engine.isRunningGroup(group) && engine.runs.latest(made[1])?.status == .failed }
            check("a run in order stops at the first failure", failedRun && order() == ["publish", "check"] && engine.runs.runs[made[0]]?.count == 1, "\(order())")
            model.groupSelection = group
            await picture("34-group-stopped-at-a-failure")

            // Stop.
            _ = step("check", sleep: 30)
            try? FileManager.default.removeItem(at: log)
            model.runGroup(group)
            await until(8) { engine.isRunning(made[1]) && order() == ["publish", "check"] }
            model.stopGroup(group)
            let halted = await until(8) { !engine.isRunningGroup(group) && !engine.isRunning(made[1]) }
            check("Stop ends the job that is running and leaves the rest", halted && engine.runs.latest(made[1])?.status == .stopped && order() == ["publish", "check"], "\(order())")

            // Run all together. The order is Publish, Check links, Build site.
            _ = step("check", sleep: 1.5)
            try? FileManager.default.removeItem(at: log)
            model.groupSelection = group
            let counts = made.map { engine.runs.runs[$0]?.count ?? 0 }
            model.runGroup(group, mode: .together)
            let all = await until(8) { order().count == 3 && engine.isRunning(made[1]) }
            check("Run all together starts every job at once", all && Set(order()) == ["publish", "check", "build"] && engine.groupRuns[group]?.mode == .together, "\(order())")
            await picture("47-group-running-together")
            let togetherDone = await until(10) { !engine.isRunningGroup(group) }
            check("and ends when the last of them has, each run recorded as started by the group", togetherDone && zip(made, counts).allSatisfy { id, count in
                engine.runs.runs[id]?.count == count + 1 && engine.runs.latest(id)?.trigger == .group && engine.runs.latest(id)?.status == .succeeded
            })
            _ = step("check", sleep: 30)
            _ = step("build", sleep: 30)
            model.runGroup(group, mode: .together)
            await until(8) { engine.isRunning(made[0]) && engine.isRunning(made[1]) && engine.runs.latest(made[2])?.status == .succeeded && !engine.isRunning(made[2]) }
            model.stopGroup(group)
            let allHalted = await until(8) { !engine.isRunningGroup(group) && !engine.isRunning(made[0]) && !engine.isRunning(made[1]) }
            check("Stop ends every job of a run together that is still going", allHalted && engine.runs.latest(made[0])?.status == .stopped && engine.runs.latest(made[1])?.status == .stopped && engine.runs.latest(made[2])?.status == .succeeded)
            _ = step("build")

            // The button's two parts: the arrow opens a menu, the rest runs in order.
            model.groupSelection = group
            await pause(0.4)
            let ways = await self.menu(arrowOf: "split:run-group", picture: "48-split-button-menu")
            check("the arrow beside Run all in order offers both ways to run", ways == ["Run all in order", "Run all together"], "\(String(describing: ways)); \(about("split:run-group"))")
            check("and opening the menu started nothing", !engine.isRunningGroup(group))
            if let window = main, let split = handle("split:run-group") {
                let box = split.convert(split.bounds, to: nil)
                let point = NSPoint(x: box.minX + 40, y: box.midY)
                await front()
                mouse(.leftMouseDown, point, in: window)
                mouse(.leftMouseUp, point, in: window)
                let began = await until(4) { engine.groupRuns[group]?.mode == .inOrder }
                check("clicking the button itself runs in order", began, "\(String(describing: engine.groupRuns[group])); \(about("split:run-group"))")
                await until(8) { engine.isRunning(made[1]) }
                model.stopGroup(group)
                await until(8) { !engine.isRunningGroup(group) && !engine.isRunning(made[1]) }
            } else {
                check("the split button was found", false)
            }

            // Into a group and out again, with the run history following.
            let history = engine.runs.runs["check-disk"]?.map(\.id) ?? []
            let schedule = entry("check-disk")?.job.schedule
            model.selection = "check-disk"
            model.move("check-disk", toGroup: group)
            let inside = "\(group)/check-disk"
            check("Move to group puts the job in the group's file and removes its own", entry(inside)?.job.schedule == schedule && entry("check-disk") == nil && !exists("jobs/check-disk.yaml") && ids().last == inside, fileText(group))
            check("its run history and its schedule go with it", !history.isEmpty && engine.runs.runs[inside]?.map(\.id) == history && engine.runs.runs["check-disk"] == nil && engine.scheduler.nextRuns[inside] != nil && engine.scheduler.nextRuns["check-disk"] == nil, "\(history.count) runs")
            check("and it stays selected", model.selection == inside, "\(String(describing: model.selection))")
            model.removeFromGroup(inside)
            check("Remove from group gives it a file of its own again, with its history", entry("check-disk")?.job.schedule == schedule && exists("jobs/check-disk.yaml") && engine.runs.runs["check-disk"]?.map(\.id) == history && ids().count == 3 && model.selection == "check-disk", fileText("check-disk"))
            model.runNow(made[1])
            await until(8) { engine.isRunning(made[1]) }
            model.removeFromGroup(made[1])
            check("a job is not moved while it is running", ids().contains(made[1]) && model.alertMessage != nil)
            model.alertMessage = nil
            model.stop(made[1])
            await until(8) { !engine.isRunning(made[1]) }

            // Names. The order is still Publish, Check links, Build site.
            if let entry = entry(made[2]) { model.askToRename(job: entry) }
            model.namePrompt?.text = "Publish site"
            model.commitNamePrompt()
            if let entry = engine.jobs.group(group) { model.askToRename(group: entry) }
            model.namePrompt?.text = "Site release"
            model.commitNamePrompt()
            check("Rename changes the names and keeps the ids and the file", entry(made[2])?.job.name == "Publish site" && engine.jobs.group(group)?.name == "Site release" && fileText(group).hasPrefix("name: Site release\njobs:\n  - id: SCH-4\n    name: Publish site\n"), fileText(group).replacingOccurrences(of: "\n", with: " | "))

            if var publish = entry(made[2])?.job {
                publish.startTriggers = [.every(minutes: 60), .afterSuccess(jobID: made[0])]
                model.update(publish)
                model.selection = publish.id
                model.tab = .configuration
                await picture("34-start-triggers")
                model.runNow(made[0])
                let linked = await until(10) {
                    let run = engine.runs.latest(publish.id)
                    return run?.status == .succeeded && run?.trigger == .afterSuccess
                        && run?.sourceRunID == engine.runs.latest(made[0])?.id
                }
                check("Build starts Publish and records the source run", linked)
                publish.startTriggers = []
                model.update(publish)
            }

            // A mistake in the group's file.
            let good = fileText(group)
            write("jobs/\(group).yaml", good.replacingOccurrences(of: "name: Site release", with: "nmae: Site release"))
            let broke = await until { engine.jobs.group(group)?.error != nil }
            check("a broken group file is reported, and its jobs keep their last valid settings", broke && engine.jobs.group(group)?.error?.description == "Line 1: Unknown key “nmae”. Did you mean “name”?" && ids().count == 3, "\(String(describing: engine.jobs.group(group)?.error))")
            model.groupSelection = group
            await picture("35-group-file-error")
            model.restoreLastValid(group)
            check("Restore puts the group's file back", engine.jobs.group(group)?.error == nil && fileText(group) == good, fileText(group))

            // Deleting: a job in the group, then the group.
            model.selection = made[1]
            model.deleteCandidate = entry(made[1])
            await picture("36-delete-job-in-a-group")
            model.deleteCandidate = nil
            if let entry = entry(made[1]) { model.delete(entry) }
            check("deleting a job in a group takes it out of the file, with its history", ids() == [made[2], made[0]] && exists("jobs/\(group).yaml") && engine.runs.runs[made[1]] == nil && !exists("support/runs/\(made[1])"), "\(ids())")
            check("and selects the job that took its place", model.selection == made[0], "\(String(describing: model.selection))")
            model.deleteGroupCandidate = engine.jobs.group(group)
            await picture("37-delete-group")
            model.deleteGroupCandidate = nil
            var trashed: URL?
            engine.jobs.trash = { url in
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                trashed = result as URL?
            }
            if let entry = engine.jobs.group(group) { model.deleteGroup(entry) }
            let inTrash = trashed.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            check("deleting a group moves its file to the Trash and removes its jobs and their history", engine.jobs.groups.isEmpty && inTrash && !exists("jobs/\(group).yaml") && engine.runs.runs.keys.allSatisfy { Job.groupID(of: $0) == nil } && engine.jobs.entries.count == 4, "\(String(describing: trashed))")
            check("and shows something that is still there", model.selectedEntry != nil, "\(String(describing: model.shown))")
            if let trashed {
                let removed = (try? FileManager.default.removeItem(at: trashed)) != nil
                note(removed ? "Removed the walkthrough's group file from the Trash again." : "Left in the Trash: \(trashed.path)")
            }
            model.tab = .runs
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
            await sidebarEdge()
            await agents()
        }

        // MARK: The sidebar's edge

        func sidebarEdge() async {
            guard let window = main else { return }
            let settings = model.settings
            await front()
            let frame = window.frame
            /// Where the sidebar ends on screen: the middle of its dividing line's handle.
            func edge() -> Double { handle("divider").map { Double(centre(of: $0).x) + 0.5 } ?? -1 }
            func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1 }
            let most = (frame.width * AppSettings.maxSidebarShare).rounded(.down)

            model.selection = "check-disk"
            model.tab = .runs
            await pause(0.3)
            check("the sidebar starts as wide as designed", settings.sidebarWidth == AppSettings.defaultSidebarWidth && near(edge(), 256), "\(settings.sidebarWidth) \(edge())")
            await drag("divider", right: 60)
            check("dragging its edge to the right makes it wider", settings.sidebarWidth == 316 && near(edge(), 316), "\(settings.sidebarWidth) \(edge())")
            await drag("divider", right: 900)
            check("it stops at 40% of the window", settings.sidebarWidth == most && near(edge(), most), "\(settings.sidebarWidth) \(edge()) of \(frame.width)")
            await picture("49-sidebar-at-its-widest")
            await drag("divider", right: -900)
            check("and at its narrowest, 200 points", settings.sidebarWidth == AppSettings.minSidebarWidth && near(edge(), 200), "\(settings.sidebarWidth) \(edge())")
            await picture("50-sidebar-at-its-narrowest")
            check("dragging the edge does not move the window", window.frame == frame, "\(window.frame)")
            await drag("divider", right: 2)
            check("a press that barely moves leaves it alone", settings.sidebarWidth == AppSettings.minSidebarWidth)
            await doubleClick("divider")
            check("a double-click puts it back", settings.sidebarWidth == AppSettings.defaultSidebarWidth && near(edge(), 256), "\(settings.sidebarWidth) \(edge())")

            // A window too small for the width asked for.
            settings.sidebarWidth = 440
            await pause(0.4)
            check("a width within the limits is shown as asked", near(edge(), 440), "\(edge())")
            window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 880, height: 600), display: true)
            await pause(0.6)
            check("a smaller window narrows it to 40%, and the width asked for is kept", near(edge(), 352) && settings.sidebarWidth == 440, "\(edge()) \(settings.sidebarWidth) in \(window.frame.width)")
            await picture("51-smallest-window-sidebar-widest")
            window.setFrame(frame, display: true)
            await pause(0.6)
            check("and a larger window gives it back", near(edge(), 440), "\(edge())")
            check("the width is remembered", AppSettings(defaults: AppModel.defaults).sidebarWidth == 440)
            settings.sidebarWidth = AppSettings.defaultSidebarWidth
            await pause(0.3)
        }

        // MARK: Agents (MCP)

        /// Collects what a process prints, a line at a time.
        final class LineBox: @unchecked Sendable {
            private let lock = NSLock()
            private var pending = Data()
            private var lines: [String] = []

            func feed(_ data: Data) {
                lock.lock()
                defer { lock.unlock() }
                pending.append(data)
                while let end = pending.firstIndex(of: 10) {
                    lines.append(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                    pending.removeSubrange(pending.startIndex...end)
                }
            }

            var all: [String] {
                lock.lock()
                defer { lock.unlock() }
                return lines
            }
        }

        /// The `scheduler-mcp` command, launched the way an MCP client launches it.
        final class Command {
            let process = Process()
            let input = Pipe()
            let lines = LineBox()
            let errors = LineBox()

            init?(path: String) {
                let output = Pipe(), problems = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.standardInput = input
                process.standardOutput = output
                process.standardError = problems
                for (pipe, box) in [(output, lines), (problems, errors)] {
                    pipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if data.isEmpty { handle.readabilityHandler = nil } else { box.feed(data) }
                    }
                }
                do { try process.run() } catch { return nil }
            }

            func send(_ data: Data) { try? input.fileHandleForWriting.write(contentsOf: data + Data([10])) }
            func close() { try? input.fileHandleForWriting.close() }
        }

        /// What a tool call came back with.
        struct ToolAnswer {
            var failed = true
            var content: [String: Any] = [:]
            var text = ""

            init(_ answer: [String: Any]) {
                guard let result = answer["result"] as? [String: Any] else {
                    text = "\(answer)"
                    return
                }
                failed = result["isError"] as? Bool ?? false
                content = result["structuredContent"] as? [String: Any] ?? [:]
                text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            }
        }

        static let newest = "2026-07-28"
        var requests = 0

        /// A request as a client of the newest revision sends it: no handshake, what it speaks said each time.
        func request(_ method: String, _ params: [String: Any]) -> (id: Int, body: Data) {
            requests += 1
            var params = params
            params["_meta"] = ["io.modelcontextprotocol/protocolVersion": Self.newest, "io.modelcontextprotocol/clientCapabilities": [String: Any]()]
            let message: [String: Any] = ["jsonrpc": "2.0", "id": requests, "method": method, "params": params]
            return (requests, (try? JSONSerialization.data(withJSONObject: message)) ?? Data())
        }

        /// The server's name in its answer to server/discover.
        func serverName(_ answer: [String: Any]) -> String? {
            let meta = (answer["result"] as? [String: Any])?["_meta"] as? [String: Any]
            return (meta?["io.modelcontextprotocol/serverInfo"] as? [String: Any])?["name"] as? String
        }

        /// One request over HTTP. A status of -1 means nobody answered.
        func http(_ method: String, _ params: [String: Any] = [:], port: Int, token: String?, origin: String? = nil) async -> (status: Int, answer: [String: Any]) {
            var post = URLRequest(url: URL(string: MCPService.endpoint(port: port))!)
            post.httpMethod = "POST"
            post.httpBody = request(method, params).body
            post.timeoutInterval = 40
            post.setValue("application/json", forHTTPHeaderField: "Content-Type")
            post.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            post.setValue(Self.newest, forHTTPHeaderField: "MCP-Protocol-Version")
            post.setValue(method, forHTTPHeaderField: "Mcp-Method")
            if let name = params["name"] as? String { post.setValue(name, forHTTPHeaderField: "Mcp-Name") }
            if let token { post.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let origin { post.setValue(origin, forHTTPHeaderField: "Origin") }
            // A session of its own each time, so no connection is kept from before a restart.
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, response) = try? await session.data(for: post), let http = response as? HTTPURLResponse else { return (-1, [:]) }
            return (http.statusCode, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }

        /// One request through the command: a line in, and the line that answers it out.
        func ask(_ command: Command, _ method: String, _ params: [String: Any] = [:]) async -> [String: Any] {
            let (id, body) = request(method, params)
            command.send(body)
            var answer: [String: Any] = [:]
            await until(40) {
                for line in command.lines.all {
                    if let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], object["id"] as? Int == id {
                        answer = object
                        return true
                    }
                }
                return false
            }
            return answer
        }

        /// A port nothing is listening on, found by asking the system for one and letting it go.
        func sparePort() -> Int {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(descriptor) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 }
            }
            return bound ? Int(UInt16(bigEndian: address.sin_port)) : 47999
        }

        /// This Mac's address on its network, if it has one: where a listener for this Mac only must not answer.
        func networkAddress() -> String? {
            var first: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&first) == 0 else { return nil }
            defer { freeifaddrs(first) }
            var here = first
            while let interface = here {
                defer { here = interface.pointee.ifa_next }
                guard let address = interface.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                      interface.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0, interface.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: host)
                }
            }
            return nil
        }

        /// Whether anything accepts a connection at `host:port`.
        func answers(_ host: String, _ port: Int) -> Bool {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(descriptor) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(port).bigEndian
            address.sin_addr.s_addr = inet_addr(host)
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
        }

        func agents() async {
            let engine = model.engine
            let service = model.mcp
            let access = service.access
            let socketFile = URL(fileURLWithPath: access.socketPath)
            func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

            check("agents cannot connect until that is switched on", service.state == .off && !model.settings.mcpEnabled && !exists(access.tokenURL) && !exists(socketFile), "\(service.state)")
            check("the scheduler-mcp command is inside the app", FileManager.default.isExecutableFile(atPath: model.mcpCommandPath) && model.mcpCommandPath.hasSuffix(".app/Contents/MacOS/scheduler-mcp"), model.mcpCommandPath)
            if let refused = Command(path: model.mcpCommandPath) {
                let ended = await until(10) { !refused.process.isRunning }
                await pause(0.2)
                check("while it is off the command says so and stops", ended && refused.process.terminationStatus == 1 && refused.errors.all.joined().contains("MCP is switched off in Scheduler") && refused.lines.all.isEmpty, "\(refused.errors.all)")
            } else {
                check("the command could be launched", false)
            }

            // The switch in Settings.
            model.settings.mcpPort = sparePort()
            model.settings.mcpEnabled = true
            model.applyMCPSettings()
            await service.settled()
            guard case .listening(let port) = service.state else {
                check("switching it on starts listening", false, "\(service.state)")
                return
            }
            let token = service.token
            check("switching it on starts listening on the port in Settings", port == model.settings.mcpPort, "\(port)")
            check("with a token and a socket that only this user can read", token.count == 64 && mode(access.tokenURL) == 0o600 && mode(socketFile) == 0o600, "\(token.count) \(String(mode(access.tokenURL), radix: 8)) \(String(mode(socketFile), radix: 8))")
            if let address = networkAddress() {
                check("it answers on this Mac only, not on the network", answers("127.0.0.1", port) && !answers(address, port))
            } else {
                note("This Mac has no network address, so listening on this Mac only was not tried from one.")
            }

            // Over HTTP.
            let unnamed = await http("server/discover", port: port, token: nil)
            let wrong = await http("server/discover", port: port, token: String(token.reversed()))
            let web = await http("server/discover", port: port, token: token, origin: "https://example.test")
            check("over HTTP a request without the token is refused, and so is one from a web page", unnamed.status == 401 && wrong.status == 401 && web.status == 403, "\(unnamed.status) \(wrong.status) \(web.status)")
            let found = await http("server/discover", port: port, token: token)
            let about = found.answer["result"] as? [String: Any]
            check("a client of the 2026-07-28 revision is answered without a handshake", found.status == 200 && (about?["supportedVersions"] as? [String])?.contains(Self.newest) == true && serverName(found.answer) == "scheduler", "\(found)")
            let listed = await http("tools/list", port: port, token: token)
            let tools = ((listed.answer["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            check("it offers its 18 tools", tools.count == 18 && Set(["list_jobs", "run_job", "run_group", "create_job", "move_job", "delete_group", "write_script"]).isSubset(of: tools), "\(tools)")

            func call(_ name: String, _ arguments: [String: Any]) async -> ToolAnswer {
                ToolAnswer(await http("tools/call", ["name": name, "arguments": arguments], port: port, token: token).answer)
            }
            write("scripts/agent.sh", "#!/bin/sh\necho \"made by an agent\"\n", executable: true)
            let script = home.appendingPathComponent("scripts/agent.sh")
            let madeGroup = await call("create_group", ["name": "Agent work"])
            let madeJob = await call("create_job", ["name": "Say hello", "run": script.path, "group": "agent-work"])
            var id = madeJob.content["id"] as? String ?? "agent-work/?"
            check("an agent makes a group and a job in it, with the next SCH- id, and the window shows them", id.hasPrefix("agent-work/SCH-") && !madeGroup.failed && !madeJob.failed && entry(id)?.job.isManual == true && engine.jobs.group("agent-work")?.jobIDs == [id] && fileText("agent-work").contains("name: Say hello"), "\(madeGroup.text) \(madeJob.text)")
            let seen = await call("list_jobs", [:])
            let seenGroups = (seen.content["groups"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            check("list_jobs gives what the sidebar shows", !seen.failed && seenGroups == engine.jobs.groups.map(\.id) && (seen.content["jobs"] as? [[String: Any]])?.count == engine.jobs.entries.count, seen.text)

            // Through the command, as a client that launches it does.
            model.selection = id
            model.tab = .runs
            guard let command = Command(path: model.mcpCommandPath) else {
                check("the command could be launched", false)
                return
            }
            func tell(_ name: String, _ arguments: [String: Any]) async -> ToolAnswer {
                ToolAnswer(await ask(command, "tools/call", ["name": name, "arguments": arguments]))
            }
            let hello = await ask(command, "server/discover")
            check("the command joins a client to the running app, with no token", serverName(hello) == "scheduler" && service.helperConnections == 1, "\(hello) \(command.errors.all)")
            let ran = await tell("run_job", ["id": id, "wait_seconds": 20])
            check("through it an agent runs the job, waits, and reads what it printed", !ran.failed && (ran.content["run"] as? [String: Any])?["status"] as? String == "succeeded" && ran.content["output"] as? String == "made by an agent", ran.text)
            check("the run is recorded as started by an agent", engine.runs.latest(id)?.trigger == .agent && engine.runs.latest(id)?.status == .succeeded)
            await picture("52-run-started-by-an-agent")
            let again = await tell("get_output", ["id": id])
            check("get_output gives the latest run's output", !again.failed && again.content["output"] as? String == "made by an agent", again.text)

            // A script written by the agent, and the group run all together.
            let wrote = await tell("write_script", ["id": id, "text": "#!/bin/sh\necho \"slow work\"\nsleep 20\n"])
            check("write_script replaces the script and keeps it runnable", !wrote.failed && (try? String(contentsOf: script, encoding: .utf8)) == "#!/bin/sh\necho \"slow work\"\nsleep 20\n" && mode(script) == 0o755, wrote.text)
            let began = await tell("run_group", ["id": "agent-work", "mode": "together"])
            await until(8) { engine.isRunning(id) }
            check("run_group starts the group's jobs together", !began.failed && engine.groupRuns["agent-work"]?.mode == .together && engine.groupRuns["agent-work"]?.byAgent == true && engine.isRunning(id), began.text)
            model.groupSelection = "agent-work"
            await picture("53-group-run-started-by-an-agent")
            let busy = await tell("move_job", ["id": id, "group": ""])
            check("what the window refuses an agent is refused too, in words it can act on", busy.failed && busy.text.contains("running") && engine.jobs.group("agent-work")?.jobIDs == [id], busy.text)
            let halted = await tell("stop_group", ["id": "agent-work"])
            let stopped = await until(8) { !engine.isRunningGroup("agent-work") && !engine.isRunning(id) }
            check("stop_group ends it", !halted.failed && stopped && engine.runs.latest(id)?.status == .stopped, halted.text)

            // Moving and changing, with the window following.
            model.selection = id
            let moved = await tell("move_job", ["id": id, "group": ""])
            id = Job.localID(of: id)
            check("move_job takes it out of its group, with its history, and the window follows it", !moved.failed && entry(id) != nil && engine.jobs.group("agent-work")?.jobIDs == [] && engine.runs.runs[id]?.count == 2 && model.selection == id, "\(moved.text) \(String(describing: model.selection))")
            let changed = await tell("update_job", ["id": id, "every_minutes": 30])
            check("update_job gives it a schedule", !changed.failed && entry(id)?.job.isManual == false && engine.scheduler.nextRuns[id] != nil && fileText(id).contains("every: 30m"), "\(changed.text) \(fileText(id))")
            let missing = await tell("run_job", ["id": "no-such-job"])
            check("a job that does not exist is an answer, not a breakdown", missing.failed && missing.text.contains("no-such-job"), missing.text)

            // Deleting, as from the window: the files go to the Trash.
            var trashed: [URL] = []
            engine.jobs.trash = { url in
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let result = result as URL? { trashed.append(result) }
            }
            let deleted = await tell("delete_job", ["id": id])
            check("delete_job moves its file to the Trash, and the window shows something that is still there", !deleted.failed && entry(id) == nil && engine.runs.runs[id] == nil && trashed.count == 1 && (model.selectedEntry != nil || model.selectedGroup != nil), "\(deleted.text) \(String(describing: model.shown))")
            let gone = await tell("delete_group", ["id": "agent-work"])
            check("delete_group removes the group", !gone.failed && engine.jobs.group("agent-work") == nil && trashed.count == 2, gone.text)
            for url in trashed { try? FileManager.default.removeItem(at: url) }
            note(trashed.allSatisfy { !exists($0) } ? "Removed the agent's two files from the Trash again." : "Left in the Trash: \(trashed.map(\.path))")

            // The settings pane as it is while listening, with one client through the command.
            await settingsPicture("54-settings-mcp-on")

            // What Settings offers to copy: a line for each client, for either way of connecting.
            let byCommand = ClientSetup.all(route: .command, commandPath: model.mcpCommandPath, port: port, token: service.token)
            let overHTTP = ClientSetup.all(route: .http, commandPath: model.mcpCommandPath, port: port, token: service.token)
            check(
                "Settings has a line for each client that launches this app's command",
                byCommand.map(\.client) == ClientSetup.Client.allCases && byCommand.allSatisfy { $0.text.hasSuffix(ClientSetup.shellWord(self.model.mcpCommandPath)) || $0.text == self.model.mcpCommandPath },
                byCommand.map(\.text).joined(separator: " | ")
            )
            check(
                "and one for each over HTTP, with the address in use and the token",
                overHTTP.map(\.client) == ClientSetup.Client.allCases && overHTTP.allSatisfy { $0.text.contains(service.token) } && overHTTP.dropLast().allSatisfy { $0.text.contains(MCPService.endpoint(port: port)) },
                overHTTP.map { $0.text.replacingOccurrences(of: service.token, with: "<token>") }.joined(separator: " | ")
            )
            await settingsPicture("55-settings-mcp-over-http", route: .http)

            // The client goes away.
            command.close()
            let left = await until(10) { !command.process.isRunning && service.helperConnections == 0 }
            check("when the client goes away the command ends and the app lets go of it", left && command.process.terminationStatus == 0, "\(command.process.isRunning) \(service.helperConnections)")

            // A new token.
            service.newToken()
            await service.settled()
            let old = await http("server/discover", port: port, token: token)
            let new = await http("server/discover", port: port, token: service.token)
            check("a new token shuts out the old one", service.token != token && old.status == 401 && new.status == 200, "\(old.status) \(new.status) \(service.state)")

            // Off again.
            let waiting = Command(path: model.mcpCommandPath)
            if let waiting { _ = await ask(waiting, "server/discover") }
            model.settings.mcpEnabled = false
            model.applyMCPSettings()
            await service.settled()
            let silent = await http("server/discover", port: port, token: service.token)
            let dropped = await until(10) { waiting?.process.isRunning == false }
            check("switching it off stops listening and ends the connections there were", service.state == .off && silent.status == -1 && !exists(socketFile) && dropped, "\(service.state) \(silent.status)")
            await settingsPicture("56-settings-mcp-off")
            model.tab = .runs
        }

        /// The MCP pane of the Settings window, shown in a plain window for the picture.
        func settingsPicture(_ name: String, route: ClientSetup.Route = .command) async {
            // The gallery shows the app where people keep it, not in this build folder.
            let installed = Walkthrough.galleryOutput != nil ? "/Applications/Scheduler.app/Contents/MacOS/scheduler-mcp" : nil
            let pane = MCPSettings(route: route, commandPath: installed).environment(model).frame(width: 480).fixedSize(horizontal: false, vertical: true)
            let host = NSWindow(contentViewController: NSHostingController(rootView: pane))
            host.title = "MCP"
            host.makeKeyAndOrderFront(nil)
            await picture(name, of: host)
            host.close()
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
            await picture("39-script-tab")

            // Edit and save in the app.
            document.text += "echo \"edited in Scheduler\"\n"
            check("typing marks the script as edited", document.isDirty && document.canSave && document.canRevert)
            check("the file is untouched until Save", !onDisk().contains("edited in Scheduler"))
            await picture("40-script-edited")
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
            await picture("41-script-changed-on-disk")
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
            await picture("42-script-missing")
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
            await picture("43-editor-dark-wrapped-no-numbers")
            model.settings.editorAppearance = .system
            model.settings.editorWrapsLines = false
            model.settings.editorFontSize = 12
            model.settings.editorShowsLineNumbers = true

            model.selection = "heartbeat"
            await until { self.model.currentDocument?.url.lastPathComponent == "heartbeat.py" }
            await picture("44-python-script")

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
            await picture("45-editor-settings-panel")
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
            await picture("46-settings-general", of: host)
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
                await picture("38-menu-bar-popover", of: popover)
                popover.close()
            }
            model.stop("slow-backup")
            await until(8) { !engine.isRunning("slow-backup") }
        }
    }
}

#endif
