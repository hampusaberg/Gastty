"""External macOS terminal benchmark. Requires Xcode CLT and the system Python."""
import argparse
from contextlib import contextmanager
import ctypes
import json
import math
import os
from pathlib import Path
import plistlib
import shutil
import signal
import statistics
import subprocess as sp
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PRESETS = {
    "gastty": ROOT / "build/Build/Products/Release/Gastty.app",
    "ghostty": Path("/Applications/Ghostty.app"),
    "iterm2": next((p for p in (Path("/Applications/iTerm.app"), Path("/Applications/iTerm2.app"))
                    if p.is_dir()), Path("/Applications/iTerm.app")),
    "terminal": Path("/System/Applications/Utilities/Terminal.app"),
    "warp": Path("/Applications/Warp.app"),
    "cmux": Path("/Applications/cmux.app"),
    "wave": Path("/Applications/Wave.app"),
}
METRICS = ("launch", "idle", "ten", "throughput", "scrollback", "latency")
SETTLE, IDLE = 2, 10
clock = time.monotonic


@contextmanager
def defer_interrupt():
    # Don't lose a Popen handle between fork and registration, or interrupt
    # cleanup midway. Blocking signals with pthread_sigmask would also block
    # them in the child across exec.
    interrupted = False

    def remember(*_):
        nonlocal interrupted
        interrupted = True

    handlers = {sig: signal.signal(sig, remember) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        yield
    finally:
        for sig, handler in handlers.items():
            signal.signal(sig, handler)
    if interrupted:
        raise KeyboardInterrupt


def command(*args):
    return sp.check_output(args, text=True).strip()


def build_probe(work):
    lib = work / "probe.dylib"
    sp.run(["xcrun", "clang", "-O2", "-fobjc-arc", "-dynamiclib", "-framework", "AppKit",
            "-framework", "ScreenCaptureKit", HERE / "probe.m", "-o", lib], check=True)
    probe = ctypes.CDLL(str(lib))
    probe.birth.restype = ctypes.c_uint64
    probe.key.restype = None
    return probe


def payload(path):
    line = ("0123456789 The quick brown fox jumps over the lazy dog "
            "\033[38;5;45mGrüße 東京 λ 🚀\033[0m\n").encode()
    block = line * 1024
    with path.open("wb") as stream:
        while stream.tell() < 100 * 1024**2:
            stream.write(block[:100 * 1024**2 - stream.tell()])


def wait_for(test, timeout, reason, process):
    end = clock() + timeout
    while clock() < end:
        if process.poll() is not None:
            raise RuntimeError(f"app exited ({process.returncode})")
        if test():
            return
        time.sleep(.005)
    raise RuntimeError(reason)


class Session:
    def __init__(self, work, app, probe):
        self.home = Path(tempfile.mkdtemp(dir=work))
        self.probe = probe
        self.app = app
        self.process = None
        self.window = None
        self.times = {}
        h = self.home
        # macOS login(1) may reset HOME. Set it again before system zshrc.
        (h / ".zshenv").write_text(f"export HOME={h} SHELL_SESSIONS_DISABLE=1\n")
        shutil.copyfile(HERE / "zshrc", h / ".zshrc")
        os.mkfifo(h / "control")
        if (work / "mixed").exists():
            os.link(work / "mixed", h / "mixed")
        if app["id"] == "com.hampusaberg.Gastty":
            support = h / "Library/Application Support" / app["id"]
            support.mkdir(parents=True)
            (support / "settings.json").write_text('{"hasCompletedOnboarding":true}')

    def launch(self):
        env = {k: os.environ[k] for k in ("USER", "LOGNAME", "TMPDIR", "__CF_USER_TEXT_ENCODING")
               if k in os.environ}
        h = str(self.home)
        env.update(HOME=h, ZDOTDIR=h, CFFIXED_USER_HOME=h, XDG_CONFIG_HOME=h + "/.config",
                   SHELL="/bin/zsh", SHELL_SESSIONS_DISABLE="1", LANG="en_US.UTF-8",
                   PATH="/usr/bin:/bin:/usr/sbin:/sbin")
        argv = [self.app["executable"]]
        if self.app["id"] == "dev.commandline.waveterm":
            argv += ["--user-data-dir=" + h + "/electron"]
        start = clock()
        with defer_interrupt():
            self.process = sp.Popen(argv, cwd=h, env=env, stdin=sp.DEVNULL, stdout=sp.DEVNULL,
                                    stderr=sp.DEVNULL, start_new_session=True)
            self.pid = self.process.pid

        def observe():
            if not self.window:
                self.window = self.probe.window_id(self.pid)
                if self.window:
                    self.times["window_ms"] = 1000 * (clock() - start)
            if "prompt_ms" not in self.times and self.markers():
                self.times["prompt_ms"] = 1000 * (clock() - start)
            return len(self.times) == 2

        wait_for(observe, 6, "missing window or zsh precmd", self.process)
        markers = self.markers()
        if len(markers) != 1:
            raise RuntimeError("expected one initial shell")
        self.grid = markers[0].read_text().strip()

    def markers(self):
        return list(self.home.glob("ready.*"))

    def send(self, cmd):
        fd = os.open(self.home / "control", os.O_WRONLY | os.O_NONBLOCK)
        try:
            os.write(fd, (cmd + "\n").encode())
        finally:
            os.close(fd)

    def timed(self, cmd):
        done = self.home / (cmd + ".done")
        self.send(cmd)
        wait_for(lambda: done.exists() and done.stat().st_size, 90, f"{cmd} timed out", self.process)
        status, elapsed = done.read_text().split()
        if status != "0" or float(elapsed) <= 0:
            raise RuntimeError(f"{cmd} failed or clock moved")
        return float(elapsed)

    def latency(self, row):
        if not self.probe.capture_window(self.window):
            raise RuntimeError("window capture unavailable")
        self.send("red")
        wait_for(lambda: self.probe.color() == 1, 3, "no red reference", self.process)
        # A separate output-only proxy when macOS denies key posting.
        post = self.probe.can_post()
        start = clock()
        if post:
            self.probe.key(self.pid, 0)
        else:
            self.send("blue")
        wait_for(lambda: self.probe.color() == -1, 3, "no blue transition", self.process)
        row["key_pixel_ms" if post else "fifo_pixel_ms"] = 1000 * (clock() - start)

    def close(self):
        p = self.process
        if p and p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=2)
            except sp.TimeoutExpired:
                p.kill()
                p.wait()


@defer_interrupt()
def cleanup(sessions, probe):
    # Snapshot ancestry while the GUI PIDs are still ours. A shell normally
    # exits on hangup, but some apps also spawn long-lived helper processes.
    descendants = {}
    try:
        children = {}
        for line in command("/bin/ps", "-axo", "pid=,ppid=").splitlines():
            pid, parent = map(int, line.split())
            children.setdefault(parent, []).append(pid)
        pending = [s.pid for s in sessions if s.process and s.process.poll() is None]
        while pending:
            parent = pending.pop()
            for pid in children.get(parent, []):
                birth = probe.birth(pid, parent)
                if birth:
                    descendants[pid] = birth
                    pending.append(pid)
    finally:
        for session in reversed(sessions):
            session.close()
        sessions.clear()
    for action in (None, signal.SIGTERM, signal.SIGKILL):
        for pid, birth in descendants.items():
            if action and probe.birth(pid, 0) == birth:
                try:
                    os.kill(pid, action)
                except ProcessLookupError:
                    pass
        end = clock() + 1
        while clock() < end:
            descendants = {pid: b for pid, b in descendants.items() if probe.birth(pid, 0) == b}
            if not descendants:
                return
            time.sleep(.025)
    raise RuntimeError(f"children still running: {list(descendants)}")


def counters(sessions):
    total = [0] * 5
    for s in sessions:
        sample = (ctypes.c_double * 5)()
        if s.process.poll() is not None or not s.probe.sample(s.pid, sample):
            raise RuntimeError("process counters unavailable")
        total = [x + y for x, y in zip(total, sample)]
    return total


def idle(sessions, row, prefix):
    time.sleep(SETTLE)
    before = counters(sessions)
    start = clock()
    time.sleep(IDLE)
    after = counters(sessions)
    duration = clock() - start
    for name, value in zip(("rss_MiB", "physical_MiB", "threads"), after):
        row[prefix + name] = value
    row[prefix + "cpu_pct"] = 100 * (after[3] - before[3]) / duration
    row[prefix + "idle_wakeups_s"] = (after[4] - before[4]) / duration


def measure(work, app, probe, metrics, layout, trial):
    sessions = []
    row = trial["values"]

    def launch():
        s = Session(work, app, probe)
        sessions.append(s)
        try:
            s.launch()
        finally:
            if s.process:
                trial.setdefault("pids", []).append(s.pid)
        return s

    try:
        try:
            s = launch()
        finally:
            if "launch" in metrics and sessions:
                row.update(sessions[0].times)
        trial["grid_at_prompt"] = s.grid
        if "idle" in metrics:
            idle(sessions, row, "one_")
        elif set(metrics) - {"launch", "ten"}:
            time.sleep(SETTLE)
        if "scrollback" in metrics or "throughput" in metrics:
            before = counters(sessions)[0]
            elapsed = s.timed("seq")
            if "throughput" in metrics:
                row["seq_s"] = elapsed
            if "scrollback" in metrics:
                time.sleep(SETTLE)
                row["after_1M_MiB"] = counters(sessions)[0]
                row["growth_MiB"] = row["after_1M_MiB"] - before
        if "throughput" in metrics:
            row["cat_s"] = s.timed("cat")
        if "latency" in metrics:
            try:
                time.sleep(.3)
                s.latency(row)
            except (RuntimeError, OSError) as err:
                trial["errors"].append(str(err))
        if "ten" in metrics:
            if layout == "windows" and app["id"] == "com.cmuxterm.app":
                raise RuntimeError("single-instance cmux needs --layout tabs")
            # Always start clean: no scrollback or screenshot activity.
            cleanup(sessions, probe)
            s = launch()
            if layout == "tabs":
                for count in range(2, 11):
                    probe.key(s.pid, 1)
                    wait_for(lambda: len(s.markers()) == count, 3, "Command-T failed", s.process)
            else:
                for _ in range(9):
                    launch()
            if sum(len(x.markers()) for x in sessions) != 10:
                raise RuntimeError("expected ten shells")
            idle(sessions, row, layout + "10_")
    except (RuntimeError, OSError) as err:
        trial["errors"].append(str(err))
    finally:
        cleanup(sessions, probe)


def summarize(trials):
    samples = {}
    for trial in trials:
        for name, value in trial["values"].items():
            samples.setdefault(name, []).append(value)
    return {name: {"n": len(data), "median": statistics.median(data),
                   "p90": sorted(data)[math.ceil(.9 * len(data)) - 1],
                   "stddev": statistics.pstdev(data)}
            for name, data in samples.items()}


def save(result, out):
    out.mkdir(parents=True, exist_ok=True)
    (out / "results.json").write_text(json.dumps(result, indent=2) + "\n")
    m = result["machine"]
    lines = [f"{result['date']} · {m['chip']} · macOS {m['macOS']} ({m['build']}) · {m['power']}", "",
             "| App | Metric | n | Median | p90 | Stddev |", "|---|---|---:|---:|---:|---:|"]
    for app in result["apps"]:
        label = app["name"] + " " + app["version"]
        for name, r in app["summary"].items():
            lines.append(f"| {label} | {name} | {r['n']} | {r['median']:.3f} | "
                         f"{r['p90']:.3f} | {r['stddev']:.3f} |")
        errors = sorted({e for trial in app["trials"] for e in trial["errors"]})
        if app.get("skip"):
            errors.append(app["skip"])
        for error in errors:
            lines.append(f"| {label} | {error} | — | — | — | — |")
    (out / "results.md").write_text("\n".join(lines) + "\n")


def describe(path, expected):
    info = plistlib.loads((path / "Contents/Info.plist").read_bytes())
    identifier = info["CFBundleIdentifier"]
    if expected and identifier != expected:
        raise ValueError(f"{path} has bundle ID {identifier}, expected {expected}")
    exe = path / "Contents/MacOS" / info["CFBundleExecutable"]
    if not exe.is_file():
        raise ValueError(f"missing executable {exe}")
    return {"name": path.stem, "id": identifier, "executable": str(exe),
            "version": info.get("CFBundleShortVersionString", "?"),
            "build": info.get("CFBundleVersion", "?"), "trials": [], "summary": {}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", help="comma-separated .app paths or presets (default gastty): "
                        + ", ".join(PRESETS) + ", all")
    parser.add_argument("--bundle-id", help="locate by bundle ID, or verify an explicit --app")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--metrics", default="all", help="comma-separated: " + ", ".join(METRICS))
    parser.add_argument("--layout", choices=["auto", "tabs", "windows"], default="auto")
    parser.add_argument("--out", type=Path, default=ROOT / "build/bench" / time.strftime("%Y%m%d-%H%M%S"))
    args = parser.parse_args()
    metrics = list(METRICS) if args.metrics == "all" else args.metrics.split(",")
    if args.runs < 1 or not set(metrics) <= set(METRICS):
        parser.error("use positive --runs and known --metrics")
    with tempfile.TemporaryDirectory(prefix="gastty-bench.", dir="/private/tmp") as tmp:
        work = Path(tmp)
        probe = build_probe(work)
        if args.bundle_id and not args.app:
            path = ctypes.create_string_buffer(4096)
            if not probe.locate(args.bundle_id.encode(), path, len(path)):
                parser.error(f"no installed app with ID {args.bundle_id}")
            paths = [Path(os.fsdecode(path.value))]
        elif args.app == "all":
            paths = [x for x in PRESETS.values() if x.is_dir()]
        else:
            paths = [PRESETS.get(a.lower(), Path(a).expanduser().resolve())
                     for a in (args.app or "gastty").split(",")]
        if not paths or (len(paths) != 1 and args.bundle_id):
            parser.error("select an installed app, or a single app with --bundle-id")
        try:
            apps = [describe(path, args.bundle_id) for path in paths]
        except (OSError, KeyError, ValueError) as err:
            parser.error(str(err))
        layout = args.layout
        if layout == "auto":
            layout = "tabs" if probe.can_post() else "windows"
        if layout == "tabs" and "ten" in metrics and not probe.can_post():
            parser.error("key posting unavailable, use --layout windows")
        if "throughput" in metrics:
            payload(work / "mixed")
        result = {
            "date": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "machine": {"chip": command("sysctl", "-n", "machdep.cpu.brand_string"),
                        "memory_bytes": int(command("sysctl", "-n", "hw.memsize")),
                        "macOS": command("sw_vers", "-productVersion"),
                        "build": command("sw_vers", "-buildVersion"),
                        "power": command("pmset", "-g", "batt").splitlines()[0]},
            "metrics": metrics, "runs": args.runs, "layout": layout, "can_post": bool(probe.can_post()),
            "settle_s": SETTLE, "idle_s": IDLE, "apps": apps,
        }
        print("Writing", args.out, flush=True)
        for app in apps:
            print(app["name"], app["version"], flush=True)
            if probe.running(app["id"].encode()):
                app["skip"] = "Already running, avoiding single-instance handoff"
                print(app["skip"], flush=True)
                save(result, args.out)
                continue
            if "launch" in metrics:
                warm = {"values": {}, "errors": []}
                measure(work, app, probe, ["launch"], layout, warm)
                app["warmup"] = warm
            for i in range(args.runs):
                trial = {"values": {}, "errors": []}
                app["trials"].append(trial)
                measure(work, app, probe, metrics, layout, trial)
                print(f"  {i + 1}/{args.runs}: {len(trial['values'])} measurements",
                      *trial["errors"], flush=True)
                app["summary"] = summarize(app["trials"])
                save(result, args.out)
        time.sleep(.5)  # let login shells finish closing history files


if __name__ == "__main__":
    def interrupt(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupt)
    main()
