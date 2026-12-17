# Scheduler

A macOS app that runs your scripts on a schedule: at a time of day, every N minutes, or only
when you start them. Jobs are small YAML files, one per job or one per group of jobs. The app
shows every run's output, live while it runs, and lets you start or stop a job by hand from the
window or from the menu bar.

Requires macOS 15 or later. Building needs Xcode 16 or later and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

## Build and run

```sh
make run        # generate the Xcode project, build, and open the app
make test       # run the logic tests (no Xcode project needed)
make release    # optimised build in build/Build/Products/Release/Scheduler.app
```

To keep it, copy the release build to your Applications folder:

```sh
make release && cp -R build/Build/Products/Release/Scheduler.app /Applications/
```

The app is signed to run on the Mac that built it. It is not sandboxed, because its job is
to run your scripts.

## Jobs

A job is a file in `~/.config/scheduler/jobs/`. The file name (without `.yaml`) is the job's id.

```yaml
name: Renew certificates
run: ~/scripts/renew-certs.sh
at: "09:30"        # or  every: 15m; leave both out for a job you start by hand
days: [mon]        # optional, with "at": mon tue wed thu fri sat sun
enabled: false     # optional, default true
```

- `every` takes minutes or hours: `15m`, `2h`. Runs are aligned to the clock, so `every: 15m`
  runs at :00, :15, :30 and :45.
- `at` is a 24-hour time in quotes. Without `days` it runs every day.
- With neither `at` nor `every` the job is manual: it has no schedule and runs only when you start
  it, by itself or as part of its group. `enabled` pauses a job's own schedule, so it means nothing
  for a manual job.
- The window is the main way to edit a job; every change there is written to the file at once.
  Edits made to the file in another editor are picked up as soon as they are saved.
- If a file cannot be read, the job is marked with the line that is wrong and keeps running on
  its last valid settings. "Restore last valid file" writes those settings back.
- Deleting a job moves its file to the Trash and removes its run history. The script is not touched.

## Groups

A group is one file that holds several jobs, in the order they run. A file is a group when it has
a `jobs` list; the file name (without `.yaml`) is the group's id.

```yaml
name: Website release
jobs:
  - name: Build site
    run: ~/scripts/build-site.sh
  - name: Check links
    run: ~/scripts/check-links.sh
  - name: Publish
    run: ~/scripts/publish-site.sh
    at: "18:00"      # a job in a group may still have a schedule of its own
```

- Each job takes the same keys as a job on its own.
- "Run all in order" on the group's page starts its jobs one after another, top to bottom, and
  stops at the first one that fails or is stopped. A job that is already running takes its turn
  when that run ends.
- A job with a schedule of its own still runs on it as well. `enabled: false` pauses only that
  schedule: a run in order still starts the job.
- Drag a job, in the sidebar or by its grip on the group's page, to change the order. The file is
  rewritten in the new order.
- Right-click a job for "Move to group" and "Remove from group". Moving a job into a group adds it
  to the group's file and removes the job's own file; taking it out gives it a file of its own
  again. Its run history goes with it both ways.
- A job's id inside a group comes from its name (`Build site` is `build-site`). When the app
  renames a job it adds an `id:` line to keep the old id, so the run history stays attached. If
  you rename a job by hand in the file, add `id: <old id>` above its `name` to do the same.
- Deleting a job in a group removes it from the group's file. Deleting a group moves its file to
  the Trash and removes the run history of its jobs.
- If a group's file cannot be read, the whole group keeps running on its last valid version.

## How jobs run

- Scripts run through your login shell, so they see the same `PATH` as in Terminal. The working
  folder is the script's own folder.
- A script that is not marked executable still runs, using the interpreter named on its first
  line (`#!/usr/bin/env python3`), or `sh` if there is none.
- A job never overlaps itself. If it is still running when its next time comes, that run is skipped.
- Stop asks the script, and everything it started, to end, then forces it after 5 seconds.
- Jobs run only while Scheduler is open. Closing the window leaves it running in the menu bar;
  quitting stops the schedule. "Open Scheduler at login" is in Settings and is off by default.
- If the Mac was asleep at a job's time of day, the job runs once when it wakes. "Every" jobs
  simply resume.
- The last 50 runs of each job are kept, with up to 5 MB of output per run.

## Scripts

The Script tab edits the job's script in the app, with syntax colours for shell, Python, Ruby and
JavaScript. Save (⌘S) writes the file; runs always use the saved file, never unsaved edits.

If another app changes the script while you have unsaved edits, a banner offers
"Keep my edits" (your next Save replaces the file) or "Use version on disk". With no unsaved
edits the new version simply loads. If the file is deleted, Save puts it back.

Font size, tab width, appearance, line wrapping, line numbers and the external editor used by
"Open in editor" are behind the settings button on the Script tab and in Settings (⌘,).

## Keyboard

| Keys | Action |
|---|---|
| ⌘N | New job |
| ⌥⌘N | New job in the group being shown |
| ⇧⌘N | New group |
| ⌘R | Run the selected job now |
| ⌘. | Stop the selected job |
| ⇧⌘R | Run all of the group's jobs in order |
| ⇧⌘. | Stop the group's run in order |
| ↑ ↓ ← → | Move through the sidebar; ← and → fold and unfold a group |
| ⌘S | Save the script |
| ⌘⌫ | Delete the selected job |
| ⌘, | Settings |
| ⌘Q | Quit (also at the bottom of the menu bar popover) |

## Where things are kept

| What | Where |
|---|---|
| Job and group files | `~/.config/scheduler/jobs/` |
| Run history and output | `~/Library/Application Support/Scheduler/runs/<job>/`, or `runs/<group>/<job>/` for a job in a group |
| Last valid copy of each file | `~/Library/Application Support/Scheduler/last-valid/` |
| Preferences | `cc.mishri.scheduler` (`~/Library/Preferences/cc.mishri.scheduler.plist`) |

To try the app without touching any of that, start it with `SCHEDULER_HOME` set to a spare folder.
Jobs then live in `<folder>/jobs`, history in `<folder>/support`, and preferences in a separate
domain, `cc.mishri.scheduler.sandbox`.

```sh
open -n --env SCHEDULER_HOME=/tmp/scheduler-trial build/Build/Products/Debug/Scheduler.app
```

## Removing it

1. In Settings, switch off "Open Scheduler at login" (or remove Scheduler under
   System Settings > General > Login Items).
2. Quit Scheduler and delete the app.
3. Delete its data, if you no longer want it:

```sh
rm -rf ~/.config/scheduler ~/Library/Application\ Support/Scheduler
defaults delete cc.mishri.scheduler
defaults delete cc.mishri.scheduler.sandbox   # only exists if SCHEDULER_HOME was used
```

Your scripts are never stored by the app; they stay wherever you keep them.

## Development

```
Package.swift              SchedulerCore library and its tests (one dependency: Yams, for YAML)
project.yml                XcodeGen spec for the app; Scheduler.xcodeproj is generated, not checked in
Sources/SchedulerCore/     everything except the views: job files, schedule, runner, history, script documents
Tests/SchedulerCoreTests/  tests for all of the above
App/                       SwiftUI views and the wiring between them and SchedulerCore
```

`make walkthrough` builds the app and has it drive itself through its main actions in a throwaway
folder (`build/walkthrough-home`): running, live output, stopping, editing a job file from outside,
a broken file and its restore, groups (making one, running it in order, a failure and Stop part-way,
reordering, moving a job in and out, renaming, deleting), the script editor and its banners,
deleting a job, hiding and showing the menu bar icon, and a scheduled run with the window closed.
It writes a pass/fail log and pictures of the window to `build/walkthrough/`.
`make walkthrough-quick` skips the wait of up to a minute for the scheduled run. The walkthrough
calls the same functions the buttons call; it does not click the buttons themselves. The exceptions
are dragging a job, clicking a job in a group and right-clicking it, where it hands the window the
mouse events a real pointer would produce. It exists only in debug builds.

`make gallery` is the same idea for the look of the app: it fills a throwaway folder
(`build/gallery-home`) with the design's sample jobs and saves a picture of each screen, in the
light and the dark appearance, to `build/gallery/`, for holding beside the design.

## Not included

A schedule for a whole group, groups inside groups, notifications, time limits for a run, per-job
environment variables, signing for distribution, and running jobs while the app is quit.
# scheduler
