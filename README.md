# Scheduler

A macOS app that runs your scripts on a schedule: at a time of day, every N minutes, or only
when you start them. Jobs are small YAML files, one per job or one per group of jobs. The app
shows every run's output, live while it runs, and lets you start or stop a job by hand from the
window or from the menu bar. If you allow it, an agent such as Claude can do the same over
[MCP](#agents-mcp).

Requires macOS 15 or later. Building needs Swift 6.2.3 or later (the MCP SDK asks for it; this was
built with Xcode 27.3) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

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
- The arrow beside that button offers "Run all together", which starts every job at once. One job
  failing does not stop the others, and the run lasts until the last of them ends. A job that is
  already running is left alone, so a job never runs twice at the same time. Stop ends every job
  the run started. A group has one run at a time, of either kind.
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

## The sidebar

Drag the line between the sidebar and the main pane to make the sidebar wider or narrower, from
200 points up to 40% of the window. Double-click the line to put it back. The width is remembered;
a window too small for it shows the sidebar at 40% until there is room again.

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

## Agents (MCP)

Scheduler can be an [MCP](https://modelcontextprotocol.io) server, so that an agent such as Claude
can see, run, create, change and delete your jobs. It is off until you switch on
"Allow agents to connect (MCP)" in Settings, under MCP, and it works only while Scheduler is open.

**A job runs a script, so an agent that may create and run jobs can run any command as you.
Connect only agents you trust.** There is one switch for all of it; an agent that can connect can
use every tool.

It speaks the stateless revision of MCP (2026-07-28, no handshake) and the older revisions that
begin with one, and can be reached in two ways:

- **Over HTTP**, at `http://127.0.0.1:47821/mcp`. It listens on this Mac only, never on the
  network. Every request must carry the token, as the header `Authorization: Bearer <token>`, and
  a request sent by a web page is refused. The token is made the first time MCP is switched on;
  "New…" in Settings replaces it, and clients set up with the old one then stop working. The port
  can be changed in Settings.
- **Through the `scheduler-mcp` command** inside the app, for clients that launch a command and
  talk to it over its input and output. It needs no token: it reaches the app through a socket
  that only your own user can open. If Scheduler is not open, the command opens it in the
  background. If MCP is switched off, the command says so and stops.

Settings shows both, ready to copy. For Claude Code, one of:

```sh
claude mcp add --transport http scheduler http://127.0.0.1:47821/mcp --header "Authorization: Bearer <token>"
claude mcp add scheduler -- /Applications/Scheduler.app/Contents/MacOS/scheduler-mcp
```

The tools:

| | |
|---|---|
| See | `list_jobs` (groups and jobs with schedule, status, last and next run), `get_job`, `list_runs`, `get_output` (the latest run's or a given run's, the end of it when it is long), `get_script` |
| Run | `run_job` and `run_group` (in order or together), each of which can wait for the end and answer with the result; `stop_job`, `stop_group` |
| Change | `create_job`, `update_job` (name, script, schedule, enabled), `delete_job`, `move_job` (into a group, out of one, or to a place in it), `create_group`, `rename_group`, `delete_group`, `write_script` |

What an agent does follows the same rules as the window: a running job cannot be moved, deleting
a job or a group moves its file to the Trash, and so on. A run an agent starts is listed with
"Agent" as its trigger, and a group's page says when its run was started by an agent.

## Keyboard

| Keys | Action |
|---|---|
| ⌘N | New job |
| ⌥⌘N | New job in the group being shown |
| ⇧⌘N | New group |
| ⌘R | Run the selected job now |
| ⌘. | Stop the selected job |
| ⇧⌘R | Run all of the group's jobs in order |
| ⌥⇧⌘R | Run all of the group's jobs together |
| ⇧⌘. | Stop the group's run |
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
| MCP token | `~/Library/Application Support/Scheduler/mcp-token`, readable by you only; made when MCP is first switched on |
| Socket for the `scheduler-mcp` command | `~/Library/Application Support/Scheduler/mcp.sock`, there only while MCP is on |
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
2. If you connected an agent, take Scheduler out of its MCP servers (for Claude Code:
   `claude mcp remove scheduler`).
3. Quit Scheduler and delete the app.
4. Delete its data, if you no longer want it:

```sh
rm -rf ~/.config/scheduler ~/Library/Application\ Support/Scheduler
defaults delete cc.mishri.scheduler
defaults delete cc.mishri.scheduler.sandbox   # only exists if SCHEDULER_HOME was used
```

Your scripts are never stored by the app; they stay wherever you keep them.

## Development

```
Package.swift              the libraries, the scheduler-mcp command and their tests. Two dependencies:
                           Yams, for YAML, and the MCP Swift SDK (modelcontextprotocol/swift-sdk)
project.yml                XcodeGen spec for the app; Scheduler.xcodeproj is generated, not checked in
Sources/SchedulerCore/     everything except the views: job files, schedule, runner, history, script documents
Sources/SchedulerMCP/      the MCP server: the tools, the HTTP listener, the socket for the command
Sources/scheduler-mcp/     the command MCP clients launch; it joins its input and output to the app
Tests/SchedulerCoreTests/  tests for the core
Tests/SchedulerMCPTests/   tests for the tools through a real MCP client, the HTTP side and the command
App/                       SwiftUI views and the wiring between them and the libraries
```

`make walkthrough` builds the app and has it drive itself through its main actions in a throwaway
folder (`build/walkthrough-home`): running, live output, stopping, editing a job file from outside,
a broken file and its restore, groups (making one, running it in order and together, a failure and
Stop part-way, reordering, moving a job in and out, renaming, deleting), the script editor and its
banners, deleting a job, hiding and showing the menu bar icon, resizing the sidebar, MCP (switching
it on, then acting as a client over HTTP and through the `scheduler-mcp` command), and a scheduled
run with the window closed.
It writes a pass/fail log and pictures of the window to `build/walkthrough/`.
`make walkthrough-quick` skips the wait of up to a minute for the scheduled run. The walkthrough
calls the same functions the buttons call; it does not click the buttons themselves. The exceptions
are dragging a job or the sidebar's edge, clicking a job in a group and right-clicking it, and the
two parts of the "Run all in order" button, where it hands the window the mouse events a real
pointer would produce. Before those it moves its window out from under the real pointer. It exists
only in debug builds.

`make gallery` is the same idea for the look of the app: it fills a throwaway folder
(`build/gallery-home`) with the design's sample jobs and saves a picture of each screen, in the
light and the dark appearance, to `build/gallery/`, for holding beside the design.

## Not included

A schedule for a whole group, groups inside groups, notifications, time limits for a run, per-job
environment variables, signing for distribution, and running jobs while the app is quit. For MCP:
reaching Scheduler from another machine, choosing which tools an agent may use, and jobs that call
MCP tools elsewhere.
# scheduler
