"""External macOS terminal benchmark. Requires Xcode CLT and the system Python."""
import argparse
from contextlib import contextmanager
import ctypes
import json
import math
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import signal
import statistics
import subprocess as sp
import tempfile
import time

from presets import PRESETS, ROOT, SINGLE_INSTANCE, prepare

HERE = Path(__file__).resolve().parent
METRICS = ("launch", "idle", "ten", "throughput", "scrollback", "latency")
SETTLE, IDLE = 5, 10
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
    integer, string = ctypes.c_int, ctypes.c_char_p
    doubles = ctypes.POINTER(ctypes.c_double)
    for func, args, result in (
        (probe.locate, [string, string, integer], integer),
        (probe.running, [string], integer),
        (probe.birth, [integer, integer], ctypes.c_uint64),
        (probe.window_id, [integer, doubles], integer),
        (probe.sample, [integer, doubles], integer),
        (probe.can_post, [], integer),
        (probe.key, [integer, integer], None),
        (probe.capture_window, [ctypes.c_uint32], integer),
        (probe.color, [], integer),
    ):
        func.argtypes, func.restype = args, result
    return probe


def payload(path):
    line = ("0123456789 The quick brown fox jumps over the lazy dog "
            "\033[38;5;45mGrüße 東京 λ 🚀\033[0m\n").encode()
    block = line * 1024
    with path.open("wb") as stream:
        while stream.tell() < 100 * 1024**2:
            stream.write(block[:100 * 1024**2 - stream.tell()])


def wait_for(test, timeout, reason, process, interval=.005):
    end = clock() + timeout
    while clock() < end:
        if process.poll() is not None:
            raise RuntimeError(f"app exited ({process.returncode})")
        if test():
            return
        time.sleep(interval)
    raise RuntimeError(reason)


class Session:
    def __init__(self, work, app, probe):
        self.home = Path(tempfile.mkdtemp(dir=work))
        self.probe = probe
        self.process = None
        self.window = None
        self.times = {}
        h = self.home
        # macOS login(1) may reset HOME. Set it again before system zshrc.
        (h / "tmp").mkdir()
        (h / ".zshenv").write_text(
            f'export HOME={shlex.quote(str(h))} SHELL_SESSIONS_DISABLE=1\nexport TMPDIR="$HOME/tmp/"\n')
        shutil.copyfile(HERE / "zshrc", h / ".zshrc")
        os.mkfifo(h / "control")
        if (work / "mixed").exists():
            os.link(work / "mixed", h / "mixed")
        self.argv = [app["executable"], *prepare(app["id"], h)]

    def launch(self):
        env = {k: os.environ[k] for k in ("USER", "LOGNAME", "__CF_USER_TEXT_ENCODING")
               if k in os.environ}
        h = str(self.home)
        env.update(HOME=h, TMPDIR=h + "/tmp/", ZDOTDIR=h, CFFIXED_USER_HOME=h,
                   XDG_CONFIG_HOME=h + "/.config", SHELL="/bin/zsh", SHELL_SESSIONS_DISABLE="1",
                   LANG="en_US.UTF-8", PATH="/usr/bin:/bin:/usr/sbin:/sbin")
        start = clock()
        with defer_interrupt():
            self.process = sp.Popen(self.argv, cwd=h, env=env, stdin=sp.DEVNULL, stdout=sp.DEVNULL,
                                    stderr=sp.DEVNULL, start_new_session=True)
            self.pid = self.process.pid

        def observe():
            if not self.window:
                self.window = self.probe.window_id(self.pid, None)
                if self.window:
                    self.times["window_ms"] = 1000 * (clock() - start)
            if "prompt_ms" not in self.times and self.markers():
                self.times["prompt_ms"] = 1000 * (clock() - start)
            return len(self.times) == 2

        wait_for(observe, 6, "missing window or zsh precmd", self.process)
        markers = self.markers()
        if len(markers) != 1:
            raise RuntimeError("expected one initial shell")

    def geometry(self, trial):
        bounds = (ctypes.c_double * 4)()
        self.window = self.probe.window_id(self.pid, bounds)
        if not self.window:
            raise RuntimeError("no settled window")
        trial["bounds_pt"] = dict(zip(("x", "y", "width", "height"), bounds))
        self.send("grid")
        path = self.home / "grid.done"
        wait_for(path.exists, 3, "missing settled grid", self.process)
        fields = path.read_text().split()
        if len(fields) != 2 or not all(len(v) <= 5 and v.isdecimal() and int(v) > 0 for v in fields):
            raise RuntimeError("invalid settled grid")
        trial["grid"] = dict(zip(("columns", "lines"), map(int, fields)))

    def markers(self):
        return [p for p in self.home.glob("ready.*") if p.suffix[1:].isdigit()]

    def send(self, cmd):
        fd = os.open(self.home / "control", os.O_WRONLY | os.O_NONBLOCK)
        try:
            os.write(fd, (cmd + "\n").encode())
        finally:
            os.close(fd)

    def timed(self, cmd):
        done = self.home / (cmd + ".done")
        start = clock()
        self.send(cmd)
        wait_for(done.exists, 90, f"{cmd} timed out", self.process, interval=.001)
        elapsed = clock() - start
        marker = done.read_bytes()
        fields = marker.split()
        if (not marker.endswith(b"\n") or len(fields) != 2
                or any(not v.isdigit() or len(v) > 3 for v in fields)):
            raise RuntimeError(f"malformed {cmd} marker")
        if fields[0] != b"0":
            raise RuntimeError(f"{cmd} producer failed")
        if fields[1] != b"0":
            raise RuntimeError(f"{cmd} DSR reply failed or timed out")
        return elapsed

    def latency(self, row):
        self.window = self.probe.window_id(self.pid, None)
        if not self.window or not self.probe.capture_window(self.window):
            raise RuntimeError("window capture unavailable")
        self.send("red")
        wait_for(lambda: self.probe.color() == 1, 3, "no red reference", self.process, interval=.001)
        # A separate output-only proxy when macOS denies key posting.
        post = self.probe.can_post()
        start = clock()
        if post:
            self.probe.key(self.pid, 0)
        else:
            self.send("blue")
        wait_for(lambda: self.probe.color() == -1, 3, "no blue transition", self.process, interval=.001)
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
        pending = []
        for s in sessions:
            if s.process and s.process.poll() is None:
                launched = probe.birth(s.pid, os.getpid())
                if launched:
                    pending.append((s.pid, launched))
        seen = set()
        while pending:
            parent, launched = pending.pop()
            if parent in seen:
                continue
            seen.add(parent)
            for pid in children.get(parent, []):
                # login(1) may be inaccessible. Follow the ps snapshot through
                # it, but only signal same-uid children with verified identities.
                pending.append((pid, launched))
                birth = probe.birth(pid, parent)
                if birth and birth >= launched:
                    descendants[pid] = birth
    finally:
        for session in reversed(sessions):
            session.close()
        sessions.clear()
    for action in (None, signal.SIGTERM, signal.SIGKILL):
        for pid, birth in descendants.items():
            if action and probe.birth(pid, 0) == birth:
                try:
                    os.kill(pid, action)
                except (ProcessLookupError, PermissionError):
                    pass
        end = clock() + 1
        while clock() < end:
            descendants = {pid: b for pid, b in descendants.items() if probe.birth(pid, 0) == b}
            if not descendants:
                return
            time.sleep(.025)
    raise RuntimeError(f"children still running: {list(descendants)}")


def counters(sessions):
    total = [0] * 6
    for s in sessions:
        sample = (ctypes.c_double * 6)()
        if s.process.poll() is not None or not s.probe.sample(s.pid, sample):
            raise RuntimeError("process counters unavailable")
        total = [x + y for x, y in zip(total, sample)]
    return total


def idle(sessions, row, prefix):
    before = counters(sessions)
    start = clock()
    time.sleep(IDLE)
    after = counters(sessions)
    duration = clock() - start
    for name, value in zip(("rss_MiB", "physical_MiB", "threads"), after):
        row[prefix + name] = value
    row[prefix + "cpu_pct"] = 100 * (after[3] - before[3]) / duration
    row[prefix + "interrupt_wakeups_s"] = (after[4] - before[4]) / duration
    row[prefix + "pkg_idle_wakeups_s"] = (after[5] - before[5]) / duration


def measure(work, app, probe, metrics, layout, trial, settle):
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
        time.sleep(settle)
        if "idle" in metrics:
            idle(sessions, row, "one_")
        s.geometry(trial)
        if "scrollback" in metrics or "throughput" in metrics:
            before = counters(sessions)
            elapsed = s.timed("seq")
            if "throughput" in metrics:
                row["seq_s"] = elapsed
            if "scrollback" in metrics:
                time.sleep(settle)
                after = counters(sessions)
                for i, name in enumerate(("rss_MiB", "physical_MiB")):
                    row["after_1M_" + name] = after[i]
                    row["growth_" + name] = after[i] - before[i]
        if "throughput" in metrics:
            row["cat_s"] = s.timed("cat")
        if "latency" in metrics:
            try:
                time.sleep(.3)
                s.latency(row)
            except (RuntimeError, OSError) as err:
                trial["errors"].append(str(err))
        if "ten" in metrics:
            if layout == "windows" and app["id"] in SINGLE_INSTANCE:
                raise RuntimeError("single-instance app needs --layout tabs")
            # Always start clean: no scrollback or screenshot activity.
            cleanup(sessions, probe)
            s = launch()
            if layout == "tabs":
                time.sleep(.3)
                for count in range(2, 11):
                    probe.key(s.pid, 1)
                    wait_for(lambda: len(s.markers()) == count, 3, "Command-T failed", s.process)
            else:
                for _ in range(9):
                    launch()
            if sum(len(x.markers()) for x in sessions) != 10:
                raise RuntimeError("expected ten shells")
            time.sleep(settle)
            idle(sessions, row, "tabs10_" if layout == "tabs" else "procs10_")
            trial["ten_geometry"] = []
            for session in sessions:
                geometry = {"pid": session.pid}
                trial["ten_geometry"].append(geometry)
                session.geometry(geometry)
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
                   "stddev": statistics.stdev(data) if len(data) >= 2 else 0}
            for name, data in samples.items()}


def save(result, out):
    out.mkdir(parents=True, exist_ok=True)
    (out / "results.json").write_text(json.dumps(result, indent=2) + "\n")
    m = result["machine"]
    lines = [f"{result['date']} · {m['chip']} · macOS {m['macOS']} ({m['build']}) · {m['power']}", "",
             "| App | Metric | n | Median | p90 | Sample stddev |", "|---|---|---:|---:|---:|---:|"]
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


def power_source():
    try:
        lines = command("pmset", "-g", "batt").splitlines()
        return lines[0] if lines else "unknown"
    except (OSError, sp.CalledProcessError):
        return "unknown"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", help="comma-separated .app paths or presets (default gastty): "
                        + ", ".join(PRESETS) + ", all")
    parser.add_argument("--bundle-id", help="locate by bundle ID, or verify an explicit --app")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--settle", type=float, default=SETTLE, help="settle time in seconds (default 5)")
    parser.add_argument("--no-warmup", action="store_true")
    parser.add_argument("--metrics", default="all", help="comma-separated: " + ", ".join(METRICS))
    parser.add_argument("--layout", choices=["auto", "tabs", "windows"], default="auto")
    parser.add_argument("--out", type=Path, default=ROOT / "build/bench" / time.strftime("%Y%m%d-%H%M%S"))
    args = parser.parse_args()
    if not math.isfinite(args.settle) or args.settle < 0:
        parser.error("--settle needs nonnegative finite seconds")
    metrics = [m.strip() for m in args.metrics.split(",")]
    if metrics == ["all"]:
        metrics = list(METRICS)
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
        elif args.app and args.app.strip() == "all":
            paths = [x for x in PRESETS.values() if x.is_dir()]
        else:
            paths = [PRESETS.get(a.lower(), Path(a).expanduser().resolve())
                     for a in map(str.strip, (args.app or "gastty").split(","))]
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
                        "power": power_source()},
            "metrics": metrics, "runs": args.runs, "layout": layout, "can_post": bool(probe.can_post()),
            "settle_s": args.settle, "idle_s": IDLE, "apps": apps,
        }
        print("Writing", args.out, flush=True)
        for app in apps:
            print(app["name"], app["version"], flush=True)
            if probe.running(app["id"].encode()):
                app["skip"] = "Already running, avoiding single-instance handoff"
                print(app["skip"], flush=True)
                save(result, args.out)
                continue
            if not args.no_warmup:
                warm = {"values": {}, "errors": []}
                measure(work, app, probe, ["launch"], layout, warm, args.settle)
                app["warmup"] = warm
            for i in range(args.runs):
                trial = {"values": {}, "errors": []}
                app["trials"].append(trial)
                measure(work, app, probe, metrics, layout, trial, args.settle)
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
