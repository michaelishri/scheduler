#!/usr/bin/env python3
"""Development check for the terminal version: the built command, in real pseudo-terminals.

The unit tests draw the screens into memory. This runs the command itself, the way a person does,
and so sees what those cannot: the terminal being taken and given back, preferences being saved
from the real program, two copies sharing the jobs, the app taking them over, and a terminal that
stops reading. Everything happens in throwaway folders under build/tui-check; the only copies of
the app it starts or ends are its own, started hidden, known by the folder in their environment.

Usage: Scripts/tui-check.py        (after `swift build`; `make tui-check` does both)
"""
import fcntl, glob, json, os, pty, select, shutil, signal, struct, subprocess, sys, termios, time, unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TUI = os.path.join(ROOT, ".build/debug/scheduler-tui")
APP = os.path.join(ROOT, "build/Build/Products/Debug/Scheduler.app")
HOMES = os.path.join(ROOT, "build/tui-check")
results = []


def check(name, passed, detail=""):
    results.append(passed)
    print(("PASS  " if passed else "FAIL  ") + name + (f"  ({detail})" if detail and not passed else ""), flush=True)
    return passed


class Screen:
    """The characters a program has drawn, worked out from the bytes it wrote."""

    def __init__(self, cols, rows):
        self.cols, self.rows = cols, rows
        self.cells = [[" "] * cols for _ in range(rows)]
        self.x = self.y = 0
        self.pending = b""
        self.modes = set()

    def feed(self, data):
        data = self.pending + data
        self.pending = b""
        i = 0
        while i < len(data):
            byte = data[i]
            if byte == 0x1B:
                end = self.escape(data, i)
                if end is None:
                    self.pending = data[i:]
                    return
                i = end
            elif byte == 0x0D:
                self.x = 0
                i += 1
            elif byte == 0x0A:
                self.y = min(self.rows - 1, self.y + 1)
                i += 1
            elif byte == 0x08:
                self.x = max(0, self.x - 1)
                i += 1
            elif byte < 0x20:
                i += 1
            else:
                length = 1 if byte < 0x80 else 2 if byte < 0xE0 else 3 if byte < 0xF0 else 4
                if i + length > len(data):
                    self.pending = data[i:]
                    return
                self.put(data[i:i + length].decode("utf-8", "replace"))
                i += length

    def put(self, character):
        if unicodedata.combining(character) or character in "️‍":
            return
        if 0 <= self.y < self.rows and 0 <= self.x < self.cols:
            self.cells[self.y][self.x] = character
        self.x += 2 if unicodedata.east_asian_width(character) in "WF" else 1

    def escape(self, data, i):
        if i + 1 >= len(data):
            return None
        kind = data[i + 1:i + 2]
        if kind == b"]":
            bell, st = data.find(b"\x07", i), data.find(b"\x1b\\", i)
            ends = [e for e in (bell + 1 if bell >= 0 else -1, st + 2 if st >= 0 else -1) if e > 0]
            return min(ends) if ends else None
        if kind != b"[":
            return i + 2
        j = i + 2
        while j < len(data) and not (0x40 <= data[j] <= 0x7E):
            j += 1
        if j >= len(data):
            return None
        self.csi(data[i + 2:j].decode("latin-1"), chr(data[j]))
        return j + 1

    def csi(self, body, final):
        private = body[:1] in "?<>="
        rest = body.lstrip("?<>=")
        numbers = [int(n) if n.isdigit() else 0 for n in rest.replace(":", ";").split(";")] if rest else []
        first = numbers[0] if numbers else 0
        if private:
            if final in "hl":
                for n in numbers:
                    (self.modes.add if final == "h" else self.modes.discard)(n)
                if 1049 in numbers:
                    self.clear()
            return
        if final in "Hf":
            self.y = max(0, (numbers[0] if numbers and numbers[0] else 1) - 1)
            self.x = max(0, (numbers[1] if len(numbers) > 1 and numbers[1] else 1) - 1)
        elif final == "A":
            self.y = max(0, self.y - (first or 1))
        elif final == "B":
            self.y = min(self.rows - 1, self.y + (first or 1))
        elif final == "C":
            self.x = min(self.cols - 1, self.x + (first or 1))
        elif final == "D":
            self.x = max(0, self.x - (first or 1))
        elif final == "G":
            self.x = max(0, (first or 1) - 1)
        elif final == "d":
            self.y = max(0, (first or 1) - 1)
        elif final == "J":
            if first in (2, 3):
                self.clear()
            elif first == 0:
                self.erase(self.y, self.x, self.cols)
                for row in range(self.y + 1, self.rows):
                    self.erase(row, 0, self.cols)
        elif final == "K":
            self.erase(self.y, self.x if first == 0 else 0, self.x + 1 if first == 1 else self.cols)
        elif final == "X":
            self.erase(self.y, self.x, self.x + (first or 1))

    def clear(self):
        for row in range(self.rows):
            self.erase(row, 0, self.cols)

    def erase(self, row, start, end):
        if 0 <= row < self.rows:
            for column in range(max(0, start), min(self.cols, end)):
                self.cells[row][column] = " "

    def lines(self):
        return ["".join(row).rstrip() for row in self.cells]

    def text(self):
        return "\n".join(self.lines())

    def find(self, wanted, before=None):
        """Where some text is on screen, as (column, row). `before` keeps the search to the left part."""
        for y, line in enumerate(self.lines()):
            x = (line if before is None else line[:before]).find(wanted)
            if x >= 0:
                return x, y
        return None


class Copy:
    """One copy of the terminal version, in a pseudo-terminal of its own."""

    def __init__(self, home, cols=100, rows=30):
        self.screen = Screen(cols, rows)
        self.code = None
        self.pid, self.master = pty.fork()
        if self.pid == 0:
            os.environ.update({"SCHEDULER_HOME": home, "TERM": "xterm-256color"})
            os.execv(TUI, [TUI])
        fcntl.ioctl(self.master, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        os.kill(self.pid, signal.SIGWINCH)

    def pump(self, seconds):
        """Reads what the copy has drawn for a while. False once it has ended."""
        end = time.time() + seconds
        while self.code is None:
            left = end - time.time()
            if left <= 0:
                return True
            ready, _, _ = select.select([self.master], [], [], min(left, 0.05))
            if not ready:
                continue
            try:
                data = os.read(self.master, 65536)
            except OSError:
                data = b""
            if not data:
                self.reap(3)
                return False
            self.screen.feed(data)
        return False

    def reap(self, seconds):
        limit = time.time() + seconds
        while self.code is None and time.time() < limit:
            done, status = os.waitpid(self.pid, os.WNOHANG)
            if done:
                self.code = os.waitstatus_to_exitcode(status)
            else:
                time.sleep(0.05)

    def send(self, text, settle=0.15):
        os.write(self.master, text.encode())
        self.pump(settle)

    def wait(self, wanted, limit=15, gone=False):
        """Waits until some text is on screen (or, with `gone`, no longer is)."""
        end = time.time() + limit
        while ((wanted in self.screen.text()) == gone) and time.time() < end:
            if not self.pump(0.02):
                break
        return (wanted in self.screen.text()) != gone

    def click(self, wanted, before=None):
        at = self.screen.find(wanted, before)
        if at is None:
            return False
        self.send("\x1b[<0;%d;%dM\x1b[<0;%d;%dm" % (at[0] + 1, at[1] + 1, at[0] + 1, at[1] + 1))
        return True

    def quit(self):
        """Asks it to quit, and says how it ended: its exit code, or None when it had to be ended."""
        if self.code is None:
            self.send("q", 0.1)
            end = time.time() + 5
            while self.code is None and time.time() < end:
                self.pump(0.1)
                self.reap(0.1)
        self.close()
        return self.code

    def close(self):
        if self.code is None:
            os.kill(self.pid, signal.SIGKILL)
            os.waitpid(self.pid, 0)
            self.code = -9
        try:
            os.close(self.master)
        except OSError:
            pass


ESC, ENTER, UP, DOWN, LEFT, RIGHT = "\x1b", "\r", "\x1b[A", "\x1b[B", "\x1b[D", "\x1b[C"
CTRL_U, CTRL_S, CTRL_END = "\x15", "\x13", "\x1b[1;5F"
SIDEBAR = 28


def seed(name, slow=30):
    home = os.path.join(HOMES, name)
    shutil.rmtree(home, ignore_errors=True)
    os.makedirs(os.path.join(home, "jobs"))
    os.makedirs(os.path.join(home, "scripts"))
    scripts = {
        "hello.sh": "#!/bin/sh\necho hello from the script\n",
        "slow.sh": "#!/bin/sh\necho started\nsleep %d\necho finished\n" % slow,
        "chatty.sh": "#!/bin/sh\ni=0\nwhile [ $i -lt 4000 ]; do echo \"line $i of a chatty job\"; i=$((i+1)); done\nsleep 2\necho the end\n",
    }
    for file, text in scripts.items():
        path = os.path.join(home, "scripts", file)
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)
    jobs = {
        "hello.yaml": "name: Hello\nrun: %s/scripts/hello.sh\n",
        "slow.yaml": "name: Slow\nrun: %s/scripts/slow.sh\n",
        "chatty.yaml": "name: Chatty\nrun: %s/scripts/chatty.sh\n",
        "nightly.yaml": "name: Nightly\njobs:\n  - name: Backup\n    run: %s/scripts/hello.sh\n",
    }
    for file, text in jobs.items():
        with open(os.path.join(home, "jobs", file), "w") as f:
            f.write(text % home)
    return home


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def runs(home, job):
    """The status of each recorded run of a job."""
    found = []
    for path in sorted(glob.glob(os.path.join(home, "support/runs", job, "*.json"))):
        try:
            found.append(json.loads(read(path)).get("status"))
        except ValueError:
            pass
    return found


def eventually(condition, limit=10, copies=()):
    end = time.time() + limit
    while time.time() < end:
        if condition():
            return True
        for copy in copies:
            copy.pump(0.02)
        time.sleep(0.05)
    return condition()


def app_pids(home):
    """The copies of the app this check started for a home: its folder is in their environment."""
    found = []
    for pid in subprocess.run(["pgrep", "-x", "Scheduler"], capture_output=True, text=True).stdout.split():
        environment = subprocess.run(["ps", "eww", "-o", "command=", "-p", pid], capture_output=True, text=True).stdout
        if ("SCHEDULER_HOME=%s " % home) in environment + " ":
            found.append(int(pid))
    return found


def open_app(home, answer=None):
    # -g and -j: hidden, and never in front of what the person is doing.
    command = ["open", "-g", "-j", "-n", "--env", "SCHEDULER_HOME=" + home]
    if answer:
        command += ["--env", "SCHEDULER_TAKEOVER=" + answer]
    subprocess.run(command + [APP], check=False)
    return eventually(lambda: app_pids(home), 10)


def end_app(home):
    for pid in app_pids(home):
        os.kill(pid, signal.SIGTERM)
    return eventually(lambda: not app_pids(home), 10)


def alone():
    print("\nOne copy, running the jobs itself")
    home = seed("alone")
    copy = Copy(home)
    try:
        check("starts, takes the jobs and lists them", copy.wait("Running jobs here") and all(copy.wait(n, 3) for n in ("Hello", "Slow", "Nightly", "Backup")))
        copy.click("Hello", SIDEBAR)
        copy.send("r")
        check("runs a job and shows its output", copy.wait("hello from the script") and copy.wait("exit 0") and runs(home, "hello") == ["succeeded"])

        # Preferences are saved by the real program: the sidebar's width, a folded group, Settings.
        copy.send("<")
        copy.send(">")
        copy.click("Nightly", SIDEBAR)
        copy.send(LEFT, 0.4)
        # In the sidebar: the group's own page, beside it, still lists the job.
        folded = copy.screen.find("Backup", SIDEBAR) is None
        copy.send(RIGHT, 0.4)
        check("folds and unfolds a group, which saves a preference", folded and copy.screen.find("Backup", SIDEBAR) is not None)
        copy.send(",")
        opened = copy.wait("Jobs are run by")
        copy.send("2")
        editor = copy.wait("Tab width", 5)
        copy.send(ESC, 0.4)
        check("opens Settings and closes it again", opened and editor and copy.wait("JOBS", 5))

        copy.click("Hello", SIDEBAR)
        copy.send("n")
        made = eventually(lambda: os.path.exists(os.path.join(home, "jobs/new-job.yaml")), 5, [copy])
        check("makes a job", made and copy.wait("New job", 5))
        copy.send("c")
        asked = copy.wait("Rename job", 5)
        copy.send(CTRL_U + "Checked" + ENTER, 0.3)
        check("renames it", asked and eventually(lambda: "name: Checked" in read(os.path.join(home, "jobs/new-job.yaml")), 5, [copy]) and copy.wait("Checked", 5))

        copy.click("Hello", SIDEBAR)
        copy.send("3")
        shown = copy.wait("#!/bin/sh", 5)
        copy.send(ENTER)
        copy.send(CTRL_END)
        copy.send("echo edited-in-the-check")
        copy.send(CTRL_S, 0.3)
        saved = eventually(lambda: read(os.path.join(home, "scripts/hello.sh")).endswith("echo edited-in-the-check"), 5, [copy])
        copy.send(ESC, 0.4)
        copy.send("2")
        copy.send("r")
        used = eventually(lambda: any("edited-in-the-check" in read(p) for p in glob.glob(os.path.join(home, "support/runs/hello/*.log"))), 10, [copy])
        check("edits a script and saves it; the next run uses it", shown and saved and used, f"shown={shown} saved={saved} used={used}")

        copy.click("Checked", SIDEBAR)
        copy.send("d")
        asked = copy.wait("Delete “Checked”?", 5)
        copy.send(RIGHT)
        copy.send(ENTER, 0.3)
        gone = eventually(lambda: not os.path.exists(os.path.join(home, "jobs/new-job.yaml")), 5, [copy])
        kept = glob.glob(os.path.join(home, "trash/*new-job.yaml"))
        check("deletes it, after asking; the file is kept in the folder's own trash", asked and gone and len(kept) == 1)
        code = copy.quit()
        check("quits and gives the terminal back", code == 0 and copy.screen.modes <= {25}, f"exit {code}, modes left on {sorted(copy.screen.modes)}")
    finally:
        copy.close()


def together():
    print("\nTwo copies")
    home = seed("together")
    first = Copy(home)
    second = None
    try:
        first.wait("Running jobs here")
        second = Copy(home)
        check("a second copy follows the first", second.wait("Connected to another terminal"))
        second.click("Hello", SIDEBAR)
        second.send("r")
        ran = second.wait("hello from the script") and eventually(lambda: runs(home, "hello") == ["succeeded"], 5, [first, second])
        first.click("Hello", SIDEBAR)
        check("a job started in the second runs in the first, and both show it", ran and first.wait("Succeeded", 5))
        code = first.quit()
        check("when the first quits, the second takes the jobs", code == 0 and second.wait("Running jobs here"))
        second.send("r")
        check("and runs them itself", eventually(lambda: runs(home, "hello") == ["succeeded", "succeeded"], 10, [second]))
        check("the second quits cleanly", second.quit() == 0)
    finally:
        first.close()
        if second:
            second.close()


def unread():
    print("\nA terminal that stops reading")
    home = seed("unread")
    owner = Copy(home)
    other = None
    try:
        owner.wait("Running jobs here")
        owner.click("Chatty", SIDEBAR)
        owner.send("r")
        owner.wait("line ", 5)
        # From here nothing reads what the owner draws, as when a connection stalls. It still runs
        # the jobs, so it must still answer a copy that joins it, and the job must still end.
        other = Copy(home)
        joined = other.wait("Connected to another terminal", 8)
        ended = eventually(lambda: runs(home, "chatty") == ["succeeded"], 15, [other])
        check("it still answers another copy and finishes the job", joined and ended, f"joined={joined} ended={ended}")
        check("once read again it shows how things are now", owner.wait("the end", 10) and owner.wait("Succeeded", 5))
        other.quit()
        check("and quits cleanly", owner.quit() == 0)
    finally:
        owner.close()
        if other:
            other.close()


def with_app():
    print("\nWith the app")
    if not os.path.isdir(APP):
        print("SKIP  the app is not built (make app): the hand-over to the app was not checked")
        return
    home = seed("app-idle")
    copy = Copy(home)
    try:
        copy.wait("Running jobs here")
        opened = open_app(home)
        check("the app opens and takes the jobs from an idle terminal version", opened and copy.wait("Connected to the app"))
        copy.click("Hello", SIDEBAR)
        copy.send("r")
        check("a job started in the terminal runs in the app", copy.wait("hello from the script") and runs(home, "hello") == ["succeeded"])
        ended = end_app(home)
        check("when the app goes, the terminal version takes the jobs back", ended and copy.wait("Running jobs here"))
        check("it quits cleanly", copy.quit() == 0)
    finally:
        copy.close()
        end_app(home)

    home = seed("app-busy", slow=60)
    copy = Copy(home)
    try:
        copy.wait("Running jobs here")
        copy.click("Slow", SIDEBAR)
        copy.send("r")
        copy.wait("started")
        open_app(home, answer="stop")
        taken = copy.wait("Connected to the app")
        check("told to stop a running job, the app stops it and takes over", taken and eventually(lambda: runs(home, "slow") == ["stopped"], 5, [copy]))
        end_app(home)
        copy.wait("Running jobs here")
        copy.click("Slow", SIDEBAR)
        copy.send("r")
        eventually(lambda: runs(home, "slow") == ["stopped", "running"], 5, [copy])
        open_app(home, answer="quit")
        left = eventually(lambda: not app_pids(home), 10, [copy])
        check("told to quit instead, the app goes and the job keeps running", left and runs(home, "slow") == ["stopped", "running"] and "Running jobs here" in copy.screen.text())
        copy.send("s")
        eventually(lambda: runs(home, "slow") == ["stopped", "stopped"], 5, [copy])
        check("it quits cleanly", copy.quit() == 0)
    finally:
        copy.close()
        end_app(home)


if not os.path.isfile(TUI):
    sys.exit("The command is not built: run `swift build` first (or `make tui-check`).")
started = time.time()
for part in (alone, together, unread, with_app):
    try:
        part()
    except Exception as error:  # A part that falls over is a failure, and the rest still run.
        check(f"{part.__name__}: {type(error).__name__}: {error}", False)
print("\n%d passed, %d failed, in %.0f s" % (sum(results), len(results) - sum(results), time.time() - started))
sys.exit(0 if all(results) else 1)
