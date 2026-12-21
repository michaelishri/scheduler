<img src="docs/images/icon.png" alt="" width="96" align="right">

# Scheduler

A Mac app that runs your scripts on a schedule and shows you what they did.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/job-dark.png">
  <img src="docs/images/job.png" alt="The Scheduler window: jobs and groups in the sidebar, and a job's runs with its output arriving live" width="820">
</picture>

Scheduler is for the small jobs you would otherwise hand to cron or launchd: renew the
certificates on Monday morning, check the disk every 15 minutes, publish the site when you say so.

- **A job is a script with start triggers.** Start it at chosen times, at regular intervals,
  after another job succeeds, or only by hand. Any one trigger can start it.
- **You see every run**: when it started, what started it, how long it took, whether it worked, and
  its output, live while it runs. The last 50 runs of each job are kept.
- **Groups** hold jobs that belong together and can run them all, one after another or at once.
- **Jobs are plain YAML files**, so you can also write, copy and version them by hand. The app picks
  up changes as you save them.
- **It lives in the menu bar**, so jobs keep running with the window closed.
- **Agents can drive it**: switch on the built-in [MCP](#agents-mcp) server and Claude Code, Codex,
  OpenCode, Pi or any other MCP client can see, run and manage your jobs.

Scheduler needs macOS 15 or later on a Mac with Apple silicon.

## Install

With [Homebrew](https://brew.sh):

```sh
brew trust --cask michaelishri/tap/scheduler
brew install --cask michaelishri/tap/scheduler
```

The first line tells Homebrew that you trust this cask, which it asks for before it installs
anything from outside its own collection. A Homebrew too old to know `brew trust` does not need it.

Or download `Scheduler-<version>.zip` from the
[latest release](https://github.com/michaelishri/scheduler/releases/latest), unzip it, and move
Scheduler to your Applications folder.

Scheduler is not notarised by Apple, so macOS refuses to open a downloaded copy the first time.
Try to open it once, then go to System Settings > Privacy & Security and choose Open Anyway. If you
would rather skip that, this clears the mark macOS puts on downloads:

```sh
xattr -dr com.apple.quarantine /Applications/Scheduler.app
```

You can also [build it yourself](#building-from-source).

## Your first job

1. Open Scheduler and press ⌘N. A new job opens on its Configuration tab.
2. Give it a name, choose the script to run, and choose **Add trigger** under
   **Start triggers**. Remove all triggers for Manual.
3. Press ⌘R to run it now. The Runs tab lists the run, and its output appears as it is printed.

That is all there is to set up. Every change is saved to the job's file at once.

The script is any file that can run: shell, Python, Ruby, anything with an interpreter on its first
line. The Script tab edits it in place, with syntax colours for shell, Python, Ruby and JavaScript.

## Jobs

A job is a file in `~/.config/scheduler/jobs/`. The file's name, without `.yaml`, is the job's id.
A job made in the app gets the next free number as its id: `SCH-1`, `SCH-2` and so on. A number is
not given out again after its job is deleted.

```yaml
name: Renew certificates
description: |-
  Refresh the certificates.
  Check the expiry dates afterwards.
run: ~/scripts/renew-certs.sh
args: [--all, "Jane Doe"]   # optional
at: "09:30"        # or  every: 15m; leave both out for a job you start by hand
days: [mon]        # optional, with "at": mon tue wed thu fri sat sun
enabled: false     # optional, default true
```

| Key | Meaning |
|---|---|
| `name` | What the job is called in the app. |
| `description` | Optional plain text, including multiple lines. Edit it in Configuration or on the group page. The information button beside the title shows the full text. |
| `run` | The script to run. `~` is your home folder. |
| `args` | Arguments for the script, as a list. Each one is passed as it is written: no shell splits or expands it. In the app they are typed on one line, with quotes around an argument that has spaces. |
| `at` | A time of day, 24-hour and in quotes. Runs every day unless `days` is given. |
| `days` | With `at`: the days to run on. |
| `every` | Minutes or hours between runs: `15m`, `2h`. Runs are aligned to the clock, so `every: 15m` runs at :00, :15, :30 and :45. |
| `enabled` | `false` pauses the job's schedule. You can still run it by hand. |

### Start triggers

Use **Duration** for a clock-aligned interval, **Schedule** for a time and days, or **After success**
to choose another job, including one in a different group. Click a trigger to edit it or use its
menu to remove it. Add as many distinct triggers as you need. No triggers means **Manual**.
The Enabled switch pauses all automatic starts together. Run Now and Run all still work.

For multiple triggers or a link to another job, use a list in place of the top-level `at`,
`days` and `every` keys. Existing files work unchanged.

```yaml
name: Publish site
run: ~/scripts/publish.sh
start_triggers:
  - at: "09:00"
    days: [mon, fri]
  - every: 2h
  - after_success: website-release/build-site
  - after_success: SCH-12
```

Each source ID refers to a job by filename or by `group-id/job-id`. Each successful run starts
the linked job independently, including when started by hand or by an agent. Failed or stopped
runs do nothing. You can chain jobs, but links cannot form a loop. A group run also triggers
jobs outside that run. Its members do not get an extra turn through the chain.

Clock triggers due together produce one run. A busy job skips new starts without queuing them.
Scheduler never replays old successes. On wake, missed times of day produce at most one run
per job and intervals resume on their usual grid.

Moving jobs in Scheduler updates links. Deleting a job or group in Scheduler removes its links
from surviving jobs and keeps their other triggers. If a source disappears on disk, Configuration
flags the link until that ID returns. Other valid triggers keep working.

Editing in the window and editing the file are the same thing. A change in the window is written to
the file at once, and a file saved in another editor is picked up straight away. If a file cannot be
read, the job is marked with the line that is wrong and keeps running on its last valid settings
until you fix it or choose "Restore last valid file".

Deleting a job moves its file to the Trash and removes its run history. Your script is never touched.

## Groups

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/group-dark.png">
  <img src="docs/images/group.png" alt="A group's page while its jobs run together" width="820">
</picture>

A group is one file that holds several jobs, in the order they run. A file is a group when it has a
`jobs` list.

```yaml
name: Website release
jobs:
  - name: Build site
    run: ~/scripts/build-site.sh
  - name: Check links
    run: ~/scripts/check-links.sh
  - name: Publish
    run: ~/scripts/publish-site.sh
    at: "18:00"      # a job in a group may still have its own triggers
```

A group's page has one button with two ways to run everything in it:

- **Run all in order** starts the jobs one after another, top to bottom, and stops at the first one
  that fails or is stopped. A job that is already running takes its turn when that run ends.
- **Run all together**, under the arrow beside it, starts every job at once. One job failing does
  not stop the others, and the run lasts until the last of them ends. A job that is already running
  is left alone.

Stop ends the run, and every job it started. A group has one run at a time.

Groups and their individual jobs each accept an optional `description` alongside `name`.

More about groups:

- Each job in a group takes the same keys as a job on its own, and one with a schedule still runs on
  it. `enabled: false` pauses its automatic triggers: a run of the group still starts the job.
- Drag a job, in the sidebar or by its grip on the group's page, to change the order.
- Right-click a job for "Move to group" and "Remove from group". Its run history goes with it.
- A job the app adds to a group is written with an `id:` line (`id: SCH-7`). A job written by hand
  without one takes its id from its name (`Build site` is `build-site`), and when the app renames
  it, it adds an `id:` line so the history stays attached. If you rename one by hand in the file,
  add `id: <old id>` above its `name` to do the same.
- Deleting a job in a group removes it from the group's file. Deleting a group moves its file to the
  Trash and removes the run history of its jobs.

## How jobs run

- Scripts run through your login shell, so they see the same `PATH` as in Terminal. The working
  folder is the script's own folder.
- A script that is not marked executable still runs, using the interpreter named on its first line
  (`#!/usr/bin/env python3`), or `sh` if there is none.
- A job never overlaps itself. If it is still running when its next time comes, that run is skipped.
- Stop asks the script, and everything it started, to end, then forces it after 5 seconds.
- **Jobs run only while Scheduler is open.** Closing the window leaves it running in the menu bar;
  quitting it stops the schedule. "Open Scheduler at login" in Settings starts it with your Mac.
- If the Mac was asleep at a job's time of day, the job runs once when it wakes. "Every" jobs simply
  carry on.
- The last 50 runs of each job are kept, with up to 5 MB of output for each.

## Around the app

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-bar-dark.png">
  <img src="docs/images/menu-bar.png" alt="The menu bar popover" width="300" align="right">
</picture>

- **The sidebar** has two lists: Groups, with every job in its place, and Activity, with what is
  running and what ran most recently. Drag its edge to make it wider or narrower, up to 40% of the
  window; double-click the edge to put it back.
- **Filter jobs** from the bottom of the sidebar or press ⇧⌘F. Click Filter again to hide the
  controls and keep the results. The blue badge counts active filters. Search names, descriptions, script paths and group details, then narrow
  results by status. Groups and Activity share the filter until you clear it or quit. Escape in
  the field clears both filters. Reorder jobs on the full group page or clear the sidebar filters.
  Run all always includes the entire group.
- **Each job** has four tabs: Runs (the history, with the output of the run you pick), Output (the
  latest run, full size), Script and Configuration.
- **The script editor** saves with ⌘S. Runs always use the saved file, never unsaved edits. If
  another app changes the script while you have unsaved edits, a banner lets you keep yours or take
  the version on disk. Font size, tab width, line wrapping, line numbers and the app used by "Open
  in editor" are in Settings.
- **The menu bar icon** shows a dot while a job is running. Its popover lists what is running, with
  the end of its output, and what ran last. From there you can start or stop a job, make a new one,
  open the window, or quit. The icon can be hidden in Settings.

<br clear="right">

## Reading output

Runs and Output render ANSI colours (including 256-colour and RGB), bold, dim, italic, underline,
strikethrough and inverse text. Progress updates can overwrite the current line using carriage
returns, backspaces and erase-line sequences. Scheduler captures output through a pipe. If a tool
only prints colours in a terminal, use its colour option, such as `--color=always`.

Markdown pipe tables with a header and a matching separator row (`| --- | ---: |`) appear as
aligned boxes. Scroll sideways to see wide tables. Other Markdown stays literal.

Follow output keeps the latest line visible when you open a running job in Runs or Output. Scroll up to pause it.

In Output, press ⌘F to search the displayed run, ⌘G or ⇧⌘G to move between matches and Escape
to close Find. Searching pauses Follow output. Turn it back on to jump to the latest line.
The Copy button removes terminal controls and preserves Markdown source. Select text and press
⌘C to copy the displayed table instead. Saved logs and agent output retain the original text.

## Agents (MCP)

Scheduler can be an [MCP](https://modelcontextprotocol.io) server, so an agent can do what you do in
the window: see jobs and their output, run and stop them, and create, change, move and delete them.
It is off until you switch on "Allow agents to connect (MCP)" in Settings > MCP.

> [!WARNING]
> A job runs a script, so an agent that can create and run jobs can run any command as you. Connect
> only agents you trust. There is one switch for everything: an agent that can connect can use every
> tool.

### Connect a client

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mcp-dark.png">
  <img src="docs/images/mcp.png" alt="The MCP pane in Settings, with a line to copy for each client" width="400" align="right">
</picture>

Settings has a line to copy for each client. The simplest way to connect is the `scheduler-mcp`
command that comes inside the app. In a terminal, run the line for your client:

```sh
claude mcp add scheduler -- /Applications/Scheduler.app/Contents/MacOS/scheduler-mcp
```

```sh
codex mcp add scheduler -- /Applications/Scheduler.app/Contents/MacOS/scheduler-mcp
```

```sh
opencode mcp add --global scheduler -- /Applications/Scheduler.app/Contents/MacOS/scheduler-mcp
```

```sh
pi mcp add scheduler -- /Applications/Scheduler.app/Contents/MacOS/scheduler-mcp
```

Any other client: have it launch that same path as its command, with no arguments.

The command needs no token, because it reaches the app through a socket that only your own user can
open. If Scheduler is not open, the command opens it in the background. If MCP is switched off, the
command says so and stops.

<br clear="right">

### Or over HTTP

For a client that cannot launch a command, Scheduler also listens at `http://127.0.0.1:47821/mcp`.

- It listens on this Mac only, never on the network, and refuses requests sent by web pages.
- Every request must carry the token from Settings, as the header `Authorization: Bearer <token>`.
- Scheduler must be open; nothing starts it for an HTTP client.
- The token is made the first time MCP is switched on. "New…" replaces it, and clients set up with
  the old one stop working until they have the new one. The port can be changed.

In Settings, switch "Connect a client" to HTTP for the same lines with the address and token filled
in. For Codex that is an entry for `~/.codex/config.toml`, because its `mcp add` takes a token only
from an environment variable.

### What an agent can do

| | Tools |
|---|---|
| See | `list_jobs` (groups and jobs with schedule, status, last and next run), `get_job`, `list_runs`, `get_output` (the latest run's or a given run's; the end of it when it is long), `get_script` |
| Run | `run_job` and `run_group` (in order or together), each of which can wait for the end and answer with the result; `stop_job`, `stop_group` |
| Change | `create_job`, `update_job` (name, description, script, schedule, enabled), `delete_job`, `move_job` (into a group, out of one, or to a place in it), `create_group`, `update_group` (name, description), `rename_group`, `delete_group`, `write_script` |

For `create_job` and `update_job`, pass `start_triggers` as a list such as
`[{"every_minutes":15},{"at":"09:00","days":["mon"]},{"after_success":"SCH-1"}]`.
This replaces the whole list. Pass `[]` for Manual or omit scheduling fields to keep the
current list on update. Legacy single-schedule arguments still work and replace all triggers.
Run results include the firing trigger and, for linked starts, the source name and run ID.

The same rules apply as in the window: a running job cannot be moved, deleting moves the file to the
Trash, and so on. A run an agent starts is listed with "Agent" as its trigger, and a group's page
says when its run was started by an agent.

Scheduler speaks the stateless revision of MCP (2026-07-28) and the earlier revisions that begin
with a handshake, so current and older clients both work.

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
| Run history and output | `~/Library/Application Support/Scheduler/runs/` |
| Last valid copy of each file | `~/Library/Application Support/Scheduler/last-valid/` |
| MCP token | `~/Library/Application Support/Scheduler/mcp-token`, readable by you only |
| Socket for the `scheduler-mcp` command | `~/Library/Application Support/Scheduler/mcp.sock`, there only while MCP is on |
| Preferences | `~/Library/Preferences/cc.mishri.scheduler.plist` |

Your scripts are not stored by the app. They stay wherever you keep them.

## Uninstall

1. In Settings, switch off "Open Scheduler at login".
2. If you connected an agent, take Scheduler out of its MCP servers: `claude mcp remove scheduler`,
   `codex mcp remove scheduler` or `pi mcp remove scheduler`. For OpenCode, delete the `scheduler`
   entry from `~/.config/opencode/opencode.json`.
3. Quit Scheduler and remove the app: `brew uninstall --cask scheduler`, or drag it to the Trash.
4. Delete its data, if you no longer want it:

```sh
rm -rf ~/.config/scheduler ~/Library/Application\ Support/Scheduler
defaults delete cc.mishri.scheduler
```

## Building from source

You need Xcode with Swift 6.2.3 or later (the MCP SDK asks for it) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make run        # generate the Xcode project, build, and open the app
make test       # run the logic tests (no Xcode project needed)
make release    # optimised build for this Mac: build/Build/Products/Release/Scheduler.app
make dist       # what a release ships: a zip of the app, built for Apple silicon, in build/dist
```

A build is signed to run on the Mac that made it. The app is not sandboxed, because its job is to
run your scripts.

```
Package.swift              the libraries, the scheduler-mcp command and their tests
project.yml                XcodeGen spec for the app; Scheduler.xcodeproj is generated, not checked in
Sources/SchedulerCore/     everything except the views: job files, schedule, runner, history, scripts
Sources/SchedulerMCP/      the MCP server: the tools, the HTTP listener, the socket for the command
Sources/scheduler-mcp/     the command MCP clients launch; it joins its input and output to the app
Tests/                     tests for the core, and for the MCP server through a real client
App/                       SwiftUI views and the wiring between them and the libraries
design/app-icon.svg        the icon's drawing; the sizes in App/Assets.xcassets are renderings of it
```

There are two dependencies: [Yams](https://github.com/jpsim/Yams) for YAML and the
[MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk).

To try the app without touching your own jobs, start it with `SCHEDULER_HOME` set to a spare folder.
Jobs then live in `<folder>/jobs`, history in `<folder>/support`, and preferences in a separate
domain, `cc.mishri.scheduler.sandbox`.

```sh
open -n --env SCHEDULER_HOME=/tmp/scheduler-trial build/Build/Products/Debug/Scheduler.app
```

### Self-checks

Debug builds can drive themselves, in a throwaway folder:

- `make walkthrough` takes the app through its main actions and writes a pass/fail log and pictures
  of the window to `build/walkthrough/`: running and stopping, live output, editing a job file from
  outside, a broken file and its restore, groups, the script editor, the menu bar icon, resizing the
  sidebar, MCP over HTTP and through the command, and a scheduled run with the window closed.
  `make walkthrough-quick` skips the wait of up to a minute for that last one.
- `make gallery` fills the app with sample jobs and saves a picture of each screen, light and dark,
  to `build/gallery/`. The pictures in this README come from it.

The walkthrough calls the same functions the buttons call. For dragging, and for a few clicks where
the pointer matters, it hands the window the mouse events a real pointer would produce, so leave the
mouse alone while it runs.

### Releasing

1. Set `MARKETING_VERSION`, and raise `CURRENT_PROJECT_VERSION`, in `project.yml`.
2. `make test`, then `make dist`. It prints the zip's SHA-256.
3. Tag the commit `v<version>` and attach `build/dist/Scheduler-<version>.zip` to a GitHub release.
4. Put the version and the SHA-256 in `Casks/scheduler.rb` in
   [michaelishri/homebrew-tap](https://github.com/michaelishri/homebrew-tap).

## Not included

A schedule for a whole group, groups inside groups, notifications, time limits for a run, per-job
environment variables, notarisation, and running jobs while the app is quit. For MCP: reaching
Scheduler from another machine, choosing which tools an agent may use, and jobs that call MCP tools
elsewhere.
