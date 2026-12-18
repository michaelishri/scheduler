<img src="docs/images/icon.png" alt="" width="96" align="right">

# Scheduler

A Mac app that runs your scripts on a schedule and shows you what they did.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/job-dark.png">
  <img src="docs/images/job.png" alt="The Scheduler window: jobs and groups in the sidebar, and a job's runs with its output arriving live" width="820">
</picture>

Scheduler is for the small jobs you would otherwise hand to cron or launchd: renew the
certificates on Monday morning, check the disk every 15 minutes, publish the site when you say so.

- **A job is a script and a schedule**: a time of day (every day or on chosen days), every so many
  minutes or hours, or no schedule at all for jobs you start yourself.
- **You see every run**: when it started, what started it, how long it took, whether it worked, and
  its output, live while it runs. The last 50 runs of each job are kept.
- **Groups** hold jobs that belong together and can run them all, one after another or at once.
- **Jobs are plain YAML files**, so you can also write, copy and version them by hand. The app picks
  up changes as you save them.
- **It lives in the menu bar**, so jobs keep running with the window closed.
- **It also runs [in the terminal](#in-the-terminal)**: the same jobs and the same pages, with or
  without the app open.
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
2. Give it a name, choose the script to run, and pick a schedule: "Manual", "Every" so many
   minutes, or "At" a time of day with the days to repeat on.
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
run: ~/scripts/renew-certs.sh
args: [--all, "Jane Doe"]   # optional
at: "09:30"        # or  every: 15m; leave both out for a job you start by hand
days: [mon]        # optional, with "at": mon tue wed thu fri sat sun
enabled: false     # optional, default true
```

| Key | Meaning |
|---|---|
| `name` | What the job is called in the app. |
| `run` | The script to run. `~` is your home folder. |
| `args` | Arguments for the script, as a list. Each one is passed as it is written: no shell splits or expands it. In the app they are typed on one line, with quotes around an argument that has spaces. |
| `at` | A time of day, 24-hour and in quotes. Runs every day unless `days` is given. |
| `days` | With `at`: the days to run on. |
| `every` | Minutes or hours between runs: `15m`, `2h`. Runs are aligned to the clock, so `every: 15m` runs at :00, :15, :30 and :45. |
| `enabled` | `false` pauses the job's schedule. You can still run it by hand. |

A job with neither `at` nor `every` is manual: it runs only when you start it, by itself or as part
of its group.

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
    at: "18:00"      # a job in a group may still have a schedule of its own
```

A group's page has one button with two ways to run everything in it:

- **Run all in order** starts the jobs one after another, top to bottom, and stops at the first one
  that fails or is stopped. A job that is already running takes its turn when that run ends.
- **Run all together**, under the arrow beside it, starts every job at once. One job failing does
  not stop the others, and the run lasts until the last of them ends. A job that is already running
  is left alone.

Stop ends the run, and every job it started. A group has one run at a time.

More about groups:

- Each job in a group takes the same keys as a job on its own, and one with a schedule still runs on
  it. `enabled: false` pauses only that schedule: a run of the group still starts the job.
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
- **Jobs run only while Scheduler is open**: the app, or its [terminal version](#in-the-terminal).
  Closing the app's window leaves it running in the menu bar; quitting it stops the schedule, unless
  a terminal version is open to carry on. "Open Scheduler at login" in Settings starts the app with
  your Mac.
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

## In the terminal

The app carries a terminal version of itself: the same sidebar, the same four tabs for each job, the
group pages, the script editor and Settings, drawn in a terminal window and driven from the keyboard
(the mouse works too).

```
  Groups   Activity           │ ▸ Certificates · 1 of 2
                              │ Renew certificates                                       ▶ Run now
 JOBS                       + │ ~/scripts/renew-certs.sh
 ▾ Certificates               │
   ● Renew certificates       │  Runs   Output   Script   Configuration
     Mondays at 09:30         │ Mondays at 09:30                       Next run Mon 21 Dec at 09:30
   ● Reload proxy             │
     Mondays at 09:45         │ Runs                                 Pick a run to read its output.
 ▾ Nightly backup             │  Started                       Trigger      Duration  Result
   ● Dump databases           │  Mon 14 Dec 09:30              Schedule     2m 03s    Succeeded
     Daily at 01:30           │  Mon 7 Dec 09:30               Schedule     4.0s      Succeeded
   ● Back up photos           │  Mon 30 Nov 09:30              Schedule     4.0s      Succeeded
     Daily at 02:00           │
   ● Prune old backups Failed │ Output      [x] Follow output  Mon 14 Dec 09:30 · Schedule · 2m 03s
     Daily at 03:00           │  $ ~/scripts/renew-certs.sh
 ● Check disk space           │  Checking 3 certificates…
   Every 15 min               │  example.test: 68 days left, skipping
 ● Clean caches               │  exit 0 · 2m 03s
   Manual                     │
 ↑↓ move  ⏎ open  r run now  Space pause  n new  d delete  ? help  q quit         Running jobs here
```

Installed with Homebrew, it is the command `scheduler`. Otherwise it is inside the app, and a link
puts it on your `PATH`:

```sh
sudo mkdir -p /usr/local/bin
sudo ln -s /Applications/Scheduler.app/Contents/MacOS/scheduler-tui /usr/local/bin/scheduler
```

Only one copy of Scheduler runs the jobs at a time, and the others follow it. The bottom line says
which this one is: "Running jobs here", "Connected to the app" or "Connected to another terminal".

| When | What happens |
|---|---|
| You start `scheduler` and the app is open | It shows the app's jobs, and what you do happens in the app. |
| You start it and nothing is open | It runs the jobs itself, for as long as it is open. |
| You start a second one | It follows the first. |
| You open the app while a terminal version runs the jobs | The app takes them over, at once if nothing is running. If something is, it asks: wait for it, stop it, or quit. The terminal version stays open and follows the app. |
| The copy that runs the jobs quits | Another that is open takes them over. Jobs that were running in it stop, and it asks before quitting when there are any. |

A terminal version that runs the jobs also answers [agents](#agents-mcp), when that is switched on.

| Keys | Action |
|---|---|
| ↑ ↓ ← → | Move; ← and → fold and unfold a group, or go between the sidebar and the page |
| Tab | Switch between the sidebar and the page |
| `g` `a` | List by Groups or by Activity |
| `1` `2` `3` `4` | Runs, Output, Script, Configuration |
| `r` `s` | Run now; stop |
| `R` `T` | Run all of a group's jobs in order; together |
| Space | Pause or resume |
| `n` `N` | New job; new group |
| `c` `m` `d` | Rename; move to a group; delete |
| `K` `J` | Move a job up or down in its group |
| `[` `]` `f` `y` | Older or newer run; follow the output; copy it |
| ⏎, Ctrl-S, Esc | On the Script tab: edit, save, stop editing |
| `e` `E` `o` | Open the script, or the job file, in your editor; show the script in Finder |
| `<` `>` | Make the sidebar narrower or wider |
| `,` | Settings |
| `?` | Every key, on one screen |
| `q` | Quit |

What is different from the window: there is no menu bar icon; the size and colours of the text are
your terminal's (light and dark are told apart); "Open in editor" uses `$VISUAL`, or else `$EDITOR`;
and a job's place in its group is changed with `K` and `J`, not by dragging. It needs a window of at
least 60 by 14 characters.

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
| Change | `create_job`, `update_job` (name, script, schedule, enabled), `delete_job`, `move_job` (into a group, out of one, or to a place in it), `create_group`, `rename_group`, `delete_group`, `write_script` |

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
| Which copy runs the jobs, and the socket the others follow it through | `~/Library/Application Support/Scheduler/owner.lock` and `control.sock` |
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
make tui        # build the terminal version and run it
make test       # run the logic tests (no Xcode project needed)
make release    # optimised build for this Mac: build/Build/Products/Release/Scheduler.app
make dist       # what a release ships: a zip of the app, built for Apple silicon, in build/dist
```

A build is signed to run on the Mac that made it. The app is not sandboxed, because its job is to
run your scripts.

```
Package.swift              the libraries, the scheduler-mcp and scheduler-tui commands and their tests
project.yml                XcodeGen spec for the app; Scheduler.xcodeproj is generated, not checked in
Sources/SchedulerCore/     everything except the views: job files, schedule, runner, history, scripts
Sources/SchedulerMCP/      the MCP server: the tools, the HTTP listener, the socket for the command
Sources/scheduler-mcp/     the command MCP clients launch; it joins its input and output to the app
Sources/SchedulerControl/  one copy runs the jobs: the lock, the socket the others follow it through, hand-over
Sources/SchedulerTUI/      the terminal version: its terminal layer, its model and its screens
Sources/scheduler-tui/     the command people run as `scheduler`
Scripts/tui-check.py       drives the built terminal version in real pseudo-terminals
Tests/                     tests for the core, for the MCP server through a real client, for two copies
                           sharing the jobs, and for the terminal version's screens, drawn into memory
App/                       SwiftUI views and the wiring between them and the libraries
design/app-icon.svg        the icon's drawing; the sizes in App/Assets.xcassets are renderings of it
```

There are two dependencies: [Yams](https://github.com/jpsim/Yams) for YAML and the
[MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk).

To try the app without touching your own jobs, start it with `SCHEDULER_HOME` set to a spare folder.
Jobs then live in `<folder>/jobs`, history in `<folder>/support`, and preferences in a separate
domain, `cc.mishri.scheduler.sandbox`. The terminal version takes the same variable, and with it
keeps what it deletes in `<folder>/trash`.

```sh
open -n --env SCHEDULER_HOME=/tmp/scheduler-trial build/Build/Products/Debug/Scheduler.app
SCHEDULER_HOME=/tmp/scheduler-trial .build/debug/scheduler-tui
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

The terminal version has two of its own:

- `make tui-check` runs the built command in real pseudo-terminals, in throwaway folders under
  `build/tui-check`, and prints a line for each thing it checks: one copy alone (run, fold a group,
  Settings, new, rename, edit and save a script, delete, quit), two copies sharing the jobs, a
  terminal that stops reading, and the app, started hidden, taking the jobs over and giving them
  back. It needs Python 3.9 or later.
- `make tui-gallery` writes each of its screens as text to `build/tui-gallery/`.

### Releasing

1. Set `MARKETING_VERSION`, and raise `CURRENT_PROJECT_VERSION`, in `project.yml`.
2. `make test`, then `make dist`. It prints the zip's SHA-256.
3. Tag the commit `v<version>` and attach `build/dist/Scheduler-<version>.zip` to a GitHub release.
4. Put the version and the SHA-256 in `Casks/scheduler.rb` in
   [michaelishri/homebrew-tap](https://github.com/michaelishri/homebrew-tap). The cask's `binary`
   line is what makes the terminal version the command `scheduler`.

## Not included

A schedule for a whole group, groups inside groups, notifications, time limits for a run, per-job
environment variables, notarisation, and running jobs with neither the app nor a terminal version
open. In the terminal: the menu bar popover, and dragging to reorder. For MCP: reaching
Scheduler from another machine, choosing which tools an agent may use, and jobs that call MCP tools
elsewhere.
