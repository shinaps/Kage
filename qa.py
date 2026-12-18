#!/usr/bin/env python3
"""Measure uniform dimming, frame timing and load on two 4K displays."""
import argparse
import contextlib
import fcntl
import functools
import hashlib
import json
import os
import plistlib
import re
import signal
from pathlib import Path
import statistics
import subprocess
import sys
import time

from Benchmarks.gpu_energy import average_watts, gpu_counter

ROOT = Path(__file__).resolve().parent
OUT = ROOT / ".build" / "qa"
APP = Path.home() / "Applications/Kage.app"
SIGNER = "Developer ID Application: SHINAPS, LIMITED LIABILITY COMPANY (33RSY8F4CU)"


def output(*args, timeout=None):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


def digest(files):
    h = hashlib.sha256()
    for path in files:
        h.update(str(path).encode() + b"\0")
        h.update(Path(path).read_bytes())
    return h.hexdigest()


@functools.lru_cache(maxsize=1)
def toolchain():
    return output("xcodebuild", "-version")


def build(name, paths, signed=False, *, flags=()):
    exe = OUT / name
    key = OUT / (name + ".key")
    signature = json.dumps([signed, flags]) + digest(paths + ["qa.py"]) + toolchain()
    if not exe.exists() or not key.exists() or key.read_text() != signature:
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                        "-O", "-whole-module-optimization", *flags, *paths, "-o", exe], check=True)
        if signed:
            subprocess.run(["codesign", "--force", "--sign", SIGNER, "--timestamp=none",
                            "--options", "runtime", exe], check=True)
        key.write_text(signature)
    return exe


def reference(brightness):
    # Composite sRGB samples on the local 4K displays. Do not change the
    # user's setting to run tests or infer expected output from the subject.
    if brightness not in (30, 40):
        raise ValueError("pixel probes calibrated for 30% or 40% brightness")
    return (86, 24, 4) if brightness == 30 else (113, 35, 7)


def analyze_dual(rows, brightness=40):
    white, shaded, _ = reference(brightness)
    # Expected states after visiting the same 9% scene from either side.
    # Check the page pixels too, so a missing second sheet cannot produce
    # an apparent pass merely because the background stayed unchanged.
    shapes = [(0, 0), (1, 1), (2, 1), (1, 1), (1, 2), (2, 2), (0, 1), (1, 2), (1, 1), (0, 0)]
    full = [(0, 0), (0, 0), (1, 0), (1, 0), (1, 1), (1, 1), (0, 1), (0, 1), (0, 1), (0, 0)]
    expected = [[i, side] for i in range(len(shapes)) for side in range(2)]
    if ([r[:2] for r in rows] != expected or
            any(len(r) != 6 or not all(0 <= v <= 255 for v in r[2:]) for r in rows)):
        raise ValueError("missing or unordered dual-display samples")
    background_error = sheet_error = 0
    for phase, side, first, near, far, background in rows:
        gray = shaded if full[phase][side] else 92
        paper = white if full[phase][side] else 255
        shape = shapes[phase][side]
        background_error = max(background_error, abs(background - gray))
        sheet_error = max(sheet_error, abs(first - paper), abs(near - (paper if shape else gray)),
                          abs(far - (paper if shape == 2 else gray)))
    metrics = dict(samples=len(rows), background_error=background_error, sheet_error=sheet_error)
    return metrics, max(background_error, sheet_error) <= 5, rows


def analyze_threshold(rows, brightness=40):
    white, shaded, dark = reference(brightness)
    expected = [[i, width, side] for i in range(17) for width in (720, 1040, 1152) for side in range(2)]
    if ([row[:3] for row in rows] != expected or
            any(len(row) != 7 or not all(0 <= v <= 255 for v in row[3:]) for row in rows)):
        raise ValueError("missing or unordered threshold samples")
    misses = early = layout_errors = 0
    for _, width, side, first, middle, edge, background in rows:
        full = width == 1152
        gray = (dark, shaded)[side] if full else (29, 91)[side]
        paper = white if full else 255
        if abs(background - gray) > 5:
            if full:
                misses += 1
            else:
                early += 1
        # Two probes between successive widths distinguish an unchanged
        # window from a correctly shaded desktop.
        if max(abs(first - paper), abs(middle - (paper if width > 720 else gray)),
               abs(edge - (paper if full else gray))) > 5:
            layout_errors += 1
    metrics = dict(samples=len(rows), misses=misses, early=early, layout_errors=layout_errors)
    return metrics, misses == early == layout_errors == 0, rows


PACE_SCENES = ("small", "large", "switch", "opening")


def measure_pace(exe, pid, *, burst=False):
    # The clock can run smoothly with Kage paused. Neither the process ID
    # nor the saved slider position tells us the two shades are present.
    check = build("Load", ["Benchmarks/Load.swift"], True)
    scenes = {}
    for scene in (("burst",) if burst else PACE_SCENES):
        subprocess.run([check, "--check-only", pid], check=True)
        scenes[scene] = json.loads(output(exe, scene, timeout=25))
        subprocess.run([check, "--check-only", pid], check=True)
    return analyze_burst(scenes["burst"]) if burst else analyze_pace(scenes)


def analyze_pace(samples):
    metrics = {}
    for scene in PACE_SCENES:
        phases = samples[scene]["phases"]
        shown = samples[scene]["presented"]
        # Ignore the initial panel/Metal startup, but require an actual
        # presentation on either side of every 400 ms observation window.
        if (len(phases) != 14 or any(b - a < 400 for a, b in zip(phases, phases[1:]))
                or len(shown) < 2 or shown[0] > phases[1] or shown[-1] < phases[-2] + 400
                or any(a > b for a, b in zip(shown, shown[1:]))):
            raise ValueError(f"incomplete {scene} presentation clock")
        actions = ("open", "close") if scene == "opening" else ("grow", "shrink")
        for parity, action in enumerate(actions, 1):
            gaps = [max(b - a for a, b in zip(shown, shown[1:])
                        if b > t and a < t + 400)
                    for t in phases[parity:13:2]]
            metrics[f"{scene}_{action}_max_ms"] = max(gaps)
            metrics[f"{scene}_{action}_stalls"] = sum(g > 25 for g in gaps)
    return metrics, not any(v for k, v in metrics.items() if k.endswith("_stalls")), samples


def analyze_burst(samples):
    """Time a separate patch. This alone cannot certify the mask or the colors."""
    phases, shown = samples["phases"], samples["presented"]
    if (len(phases) != 26 or len(shown) < 2
            or any(b - a < (60 if i % 4 == 2 else 400)
                   for i, (a, b) in enumerate(zip(phases, phases[1:])))
            or shown[0] > phases[1] or shown[-1] < phases[-2] + 400
            or any(a > b for a, b in zip(shown, shown[1:]))):
        raise ValueError("incomplete burst presentation clock")
    # Include the presentation straddling a reversal. Count the shrink
    # and rapid regrowth as a pair so a single stall is not counted twice.
    metrics = {}
    intervals = [phases[i+1] - phases[i] for i in range(2, 25, 4)]
    metrics["reversal_min_ms"] = min(intervals)
    metrics["reversal_max_ms"] = max(intervals)
    for phase, offset, name in [(1, 0, "grow"), (2, 1, "reverse"), (4, 0, "shrink")]:
        gaps = [max(b - a for a, b in zip(shown, shown[1:])
                    if b > phases[i] and a < phases[i+offset] + 400)
                for i in range(phase, 25, 4)]
        metrics[name + "_max_ms"] = max(gaps)
        metrics[name + "_stalls"] = sum(g > 25 for g in gaps)
    ok = max(intervals) <= 220 and not any(v for k, v in metrics.items() if k.endswith("_stalls"))
    return metrics, ok, samples


def analyze_appearance(rows):
    if len(rows) < 120 or any(len(r) != 9 or not all(0 <= v <= 255 for v in r[1:]) for r in rows):
        raise ValueError("incomplete appearance capture")
    # The notch is black on the sheet, gray when it is hidden. Do not
    # classify using the paper itself, which may flash or be double shaded.
    visible = [r[3] < 45 for r in rows]
    changes = [i for i in range(1, len(rows)) if visible[i] != visible[i-1]]
    gaps = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
    if (visible[0] or visible[-1] or len(changes) != 12 or min(gaps) <= 0
            or any(rows[b][0] - rows[a][0] < 250
                   for a, b in zip([0] + changes, changes + [len(rows) - 1]))):
        raise ValueError("missing or unordered appearance phases")
    paper = [r for r, shown in zip(rows, visible) if shown]
    # Include the gap into each transition and the following 200 ms.
    # A slow handover can affect controls after the paper already looks right.
    worst = [max(gaps[j] for j in range(i-1, len(gaps)) if rows[j][0] < rows[i][0] + 200)
             for i in changes]
    m = dict(frames=len(rows), openings=len(changes)//2,
             marker_errors=sum(max(r[1:3]) > 4 or (r[3] > 4 if shown else abs(r[3]-92) > 4)
                               for r, shown in zip(rows, visible)),
             background_errors=sum(abs(r[8]-92) > 4 or
                                   (not shown and max(abs(x-92) for x in r[4:6]) > 4)
                                   for r, shown in zip(rows, visible)),
             paper_errors=sum(r[4] < 245 for r in paper),
             banner_errors=sum(r[5] < 245 for r in paper),
             glyph_min=min(r[6] for r in rows), button_min=min(r[7] for r in rows),
             open_gap_ms=max(worst[::2]), close_gap_ms=max(worst[1::2]))
    ok = (m["marker_errors"] == m["background_errors"] == m["paper_errors"] == m["banner_errors"] == 0
          and min(m["glyph_min"], m["button_min"]) >= 245 and max(worst) <= 25)
    return m, ok, rows


def analyze_switch(rows, brightness=40):
    white, gray, _ = reference(brightness)
    if len(rows) < 120 or any(len(row) != 7 or not all(0 <= x <= 255 for x in row[1:]) for row in rows):
        raise ValueError("incomplete switch capture")
    if any(b[0] <= a[0] for a, b in zip(rows, rows[1:])):
        raise ValueError("unordered frames")
    # Geometry and the shade are independent. A large sheet changes the
    # edge to match the center even before the first shaded frame appears.
    def state(row):
        _, a, b, center, edge, side, glyph = row
        enabled = side < 60
        large = abs(edge - center) < abs(edge - side)
        paper, background = (white, gray) if enabled else (255, 92)
        error = max(a, b, abs(center - paper), abs(glyph - paper),
                    abs(edge - (paper if large else background)), abs(side - background))
        return large, enabled, error

    states = [state(row) for row in rows]
    def changes(column):
        return [(rows[i][0], states[i][column]) for i in range(1, len(rows))
                if states[i][column] != states[i-1][column]]

    geometry, shade = changes(0), changes(1)
    # An initially bright user desktop can still be clearing at startup.
    if shade and not shade[0][1] and geometry and shade[0][0] < geometry[0][0]:
        shade.pop(0)
    expected = [True, False] * 6
    paired = all([value for _, value in seq] == expected for seq in (geometry, shade))
    delays = [end - start for (start, _), (end, _) in zip(geometry, shade)]
    gaps = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
    window_gaps = [gap for row, gap in zip(rows[1:], gaps)
                   if any(start <= row[0] <= end for (start, _), (end, _) in zip(geometry, shade))]
    metrics = dict(frames=len(rows), transitions=len(shade), inconsistent=sum(s[2] > 5 for s in states),
                   max_enter_ms=max(delays[::2], default=-1), max_exit_ms=max(delays[1::2], default=-1),
                   max_switch_gap_ms=max(window_gaps, default=-1), max_gap_ms=max(gaps))
    ok = (paired and metrics["inconsistent"] == 0 and 0 <= min(delays) <= max(delays) <= 150
          and metrics["max_switch_gap_ms"] <= 25 and max(gaps) < 200)
    return metrics, ok, rows


def verify(app):
    subprocess.run(["codesign", "--verify", "--strict", "-R",
                    '=identifier "jp.shinaps.Kage" and anchor apple generic '
                    'and certificate 1[field.1.2.840.113635.100.6.2.6] '
                    'and certificate leaf[field.1.2.840.113635.100.6.1.13] '
                    'and certificate leaf[subject.OU] = "33RSY8F4CU"', app], check=True)


def running_pid(starting=False):
    # LaunchServices may return before the process appears. Retry only
    # pgrep's "no matches", never an ambiguous PID, path or signature.
    deadline = time.monotonic() + 4
    while True:
        try:
            return output("pgrep", "-x", "Kage")
        except subprocess.CalledProcessError as error:
            if not starting or error.returncode != 1 or time.monotonic() >= deadline:
                raise
            time.sleep(0.08)


def preferences():
    return plistlib.loads(subprocess.check_output(["defaults", "export", "jp.shinaps.Kage", "-"]))


def focus_mode(app):
    # Comparison runs can still use the installed full-display-only build.
    with (app / "Contents/Info.plist").open("rb") as stream:
        build_number = int(plistlib.load(stream)["CFBundleVersion"])
        return "always" if build_number >= 150 else "optional" if build_number >= 47 else "none"


def supports_focus(app):
    return focus_mode(app) != "none"


def current_settings(app=APP):
    settings = preferences()

    def percent(key, default, low, high):
        # Session reads numeric defaults and launch arguments as decimal strings.
        raw = str(settings.get(key, default))
        if not re.fullmatch(r"[+-]?[0-9]{1,19}", raw):
            return default
        value = int(raw)
        if not -sys.maxsize - 1 <= value <= sys.maxsize:
            return default
        return min(high, max(low, value))

    brightness = 100 - percent("strength", 15, 0, 70)
    mode = focus_mode(app)
    # Only the focus trial can launch an automatic-only build.
    if app != APP:
        return brightness, 5 if mode == "always" else 10, mode == "always"
    area = percent("brightAreaPercent", 10, 5, 95)
    focus = mode == "always" or (mode == "optional" and bool(settings.get("focusEnabled", True)))
    return brightness, area, focus


def current_brightness():
    return current_settings()[0]


def installed(app=APP, *, starting=False, brightness=40, area=None, focus=None):
    pid = running_pid(starting)
    path = app / "Contents/MacOS/Kage"
    if not pid.isdecimal() or output("ps", "-p", pid, "-o", "comm=") != str(path):
        raise ValueError(f"expected one running Kage at {app}")
    verify(app)
    actual_brightness, actual_area, actual_focus = current_settings(app)
    if focus is not None and actual_focus != focus:
        raise ValueError("page focus changed during capture")
    if area is not None and actual_area != area:
        raise ValueError("bright area threshold changed during capture")
    if actual_brightness != brightness:
        raise ValueError(f"test requires {brightness}% brightness throughout")
    return pid, digest([path])


def trial_build(*, incremental=False):
    name = "edit" if incremental else "trial"
    app = OUT / name / "Kage.app"
    inputs = ["build.sh", *sorted(Path("Sources").glob("*.swift")), *sorted(Path("Resources").glob("*"))]
    key = OUT / (name + ".key")
    expected = digest(inputs) + toolchain()
    if key.exists() and app.exists() and key.read_text() == expected:
        verify(app)
    else:
        key.unlink(missing_ok=True)
        command = ["./build.sh"]
        if incremental:
            cache = app.parent / "objects"
            cache.mkdir(parents=True, exist_ok=True)
            outputs = {"": {"swift-dependencies": str(cache / "master.swiftdeps")}}
            for source in sorted(Path("Sources").glob("*.swift")):
                outputs[str(source)] = {"object": str(cache / (source.stem + ".o")),
                                        "swift-dependencies": str(cache / (source.stem + ".swiftdeps"))}
            mapping = cache / "map.json"
            mapping.write_text(json.dumps(outputs))
            command.extend(["--incremental", mapping])
        subprocess.run(command, env=dict(os.environ, BUILD_DIR=str(app.parent)), check=True)
        verify(app)
        key.write_text(expected)
    return app


@contextlib.contextmanager
def trial(*, baseline=False, brightness=40, focus_app=None, check=None):
    # Keep the installed bundle intact, even on a failed build or a bad frame.
    # A paused installation must not be restarted into an active session.
    app = None if baseline else (focus_app or trial_build())
    if not baseline and not focus_app and focus_mode(app) == "always":
        raise ValueError("uniform trial requires a build with a full-display mode")
    check = check or build("Load", ["Benchmarks/Load.swift"], True)
    original = installed(brightness=brightness)
    subprocess.run([check, "--check-only", original[0]], check=True)
    if installed(brightness=brightness) != original:
        raise ValueError("Kage restarted before trial")
    interruptions = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
    saved = {sig: signal.getsignal(sig) for sig in interruptions}

    def interrupt(sig, frame):
        raise InterruptedError(f"trial interrupted by signal {sig}")

    def wait_for_exit():
        for _ in range(100):
            try:
                os.kill(int(original[0]), 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        raise ValueError("installed Kage still running, unable to switch")

    # Delay cancellation until the old PID is gone and every process we
    # started has a handle. Otherwise LaunchServices may reuse a dying app.
    candidate = None
    pending = []
    try:
        for sig in interruptions:
            signal.signal(sig, lambda number, frame: pending.append(number))
        try:
            os.kill(int(original[0]), signal.SIGTERM)
            wait_for_exit()
            if pending:
                interrupt(pending[0], None)
            if not baseline:
                # Override only the trial process. Never mutate saved preferences.
                options = ["-brightAreaPercent", "5", "-focusEnabled", "YES"] if focus_app else [
                    "-brightAreaPercent", "10", "-focusEnabled", "NO"]
                candidate = subprocess.Popen([app / "Contents/MacOS/Kage", *options])
            for sig in interruptions:
                signal.signal(sig, interrupt)
            if pending:
                interrupt(pending[0], None)
            if not focus_app:
                time.sleep(1)
            if baseline:
                yield None
                return
            if installed(app, brightness=brightness, starting=True)[0] != str(candidate.pid):
                raise ValueError("trial process changed")
            subprocess.run([check, "--wait-ready", str(candidate.pid)], check=True)
            yield app
        finally:
            for sig in interruptions:
                signal.signal(sig, signal.SIG_IGN)
            try:
                if candidate is not None and candidate.poll() is None:
                    candidate.terminate()
                    try:
                        candidate.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        candidate.kill()
                        candidate.wait(timeout=5)
            finally:
                wait_for_exit()
                subprocess.run(["open", "-g", APP], check=True)
                pid, binary = installed(starting=True, brightness=brightness)
                if binary != original[1]:
                    raise ValueError("installed binary changed during trial")
                subprocess.run([check, "--wait-ready", pid], check=True)
                print("RESTORED", binary[:10], flush=True)
    finally:
        for sig, handler in saved.items():
            signal.signal(sig, handler)


@contextlib.contextmanager
def exclusive():
    # All modes share the compiler cache, the display and the comparison log.
    with (OUT / "running.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("another Kage QA session is running") from error
        yield


def performance(pid, *, mixed=False, settled=False):
    exe = build("Load", ["Benchmarks/Load.swift"], True)
    ws = output("pgrep", "-x", "WindowServer")
    samples = []
    energy = gpu_counter()
    options = ["--mixed"] if mixed else ["--settled"] if settled else []
    command = [exe, *options, pid or "--without-kage"]
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
        try:
            if proc.stdout.readline().strip() != "ready":
                raise ValueError("load fixture unavailable")
            start = time.monotonic()
            while proc.poll() is None:
                values = output("ps", "-o", "pid=,time=,rss=", "-p", pid + "," + ws if pid else ws)
                states = {}
                for line in values.splitlines():
                    key, stamp, rss = line.split()
                    minutes, seconds = stamp.split(":")
                    states[key] = (int(minutes) * 60 + float(seconds), int(rss) / 1024)
                gpu = output("ioreg", "-r", "-c", "IOAccelerator", "-d", "1")
                util = re.search(r'"Device Utilization %"=(\d+)', gpu)
                if not util or (pid and pid not in states) or ws not in states:
                    raise ValueError("missing performance counters")
                joules = energy()
                samples.append((time.monotonic() - start, *states.get(pid, (None, None)),
                                states[ws][0], int(util[1]), joules))
                time.sleep(0.25)
            if proc.returncode:
                raise ValueError("load fixture exited abnormally")
        finally:
            if proc.poll() is None:
                proc.terminate()
    return summarize_load(samples, bool(pid), mixed=mixed, settled=settled)


def summarize_load(samples, running, *, mixed=False, settled=False):
    metrics = {}
    ok = True
    if running:
        metrics["peak_mib"] = round(max(s[2] for s in samples), 2)
        ok = metrics["peak_mib"] <= 80
    labels = ["idle", "dark", "mixed", "partial"] if mixed else ["still", "scroll", "move", "tiny"]
    if settled:
        labels.insert(1, "settled")
    for i, label in enumerate(labels):
        phase = [r for r in samples if 0.4 < r[0] - i * 5 < 4.9]
        if len(phase) < 8 or phase[-1][0] - phase[0][0] < 3:
            raise ValueError("not enough samples")
        for k, col in [("cpu", 1), ("windowserver", 3)]:
            if not running and k == "cpu":
                continue
            metrics[label + "_" + k] = round(100 * (phase[-1][col] - phase[0][col]) /
                                              (phase[-1][0] - phase[0][0]), 2)
        metrics[label + "_gpu"] = statistics.median(r[4] for r in phase)
        metrics[label + "_gpu_watts"] = average_watts(phase)
        if running:
            ok &= metrics[label + "_cpu"] <= (1 if i == 0 or label == "settled" else 3)
    return metrics, ok, samples


FOCUS_PHASES = ("single", "dual", "move")


def failed_phases(metrics):
    return [key for key in FOCUS_PHASES if key + "_fps" in metrics
            and (metrics[key + "_fps"] < 60 or metrics[key + "_max_ms"] > 17)]


def analyze_focus_pace(times, *, quick_phase=None):
    if quick_phase is not None and quick_phase not in FOCUS_PHASES:
        raise ValueError("unknown motion")
    phases = (quick_phase,) if quick_phase else FOCUS_PHASES
    # Short diagnostics never enter qa.py's continuous acceptance run.
    duration = 1000 if quick_phase else 3300
    # Compare like-for-like steady motion, separately from recording.
    # Include intervals straddling either boundary to catch long stalls.
    if (not times or times[0] >= 600 or times[-1] < (len(phases) - 1) * 4000 + 600 + duration
            or any(b < a for a, b in zip(times, times[1:]))):
        raise ValueError("incomplete Metal presentation timeline")
    # Multiple drawables can report one display time at startup. Count
    # that instant only once, retaining every callback in the raw record.
    presented = list(dict.fromkeys(times))
    metrics = {}
    for index, phase in enumerate(phases):
        start = index * 4000 + 600
        end = start + duration
        count = sum(start <= t < end for t in presented)
        gaps = [b - a for a, b in zip(presented, presented[1:]) if b > start and a < end]
        metrics[phase + "_fps"] = round(count * 1000 / duration, 2)
        metrics[phase + "_max_ms"] = max(gaps)
        # The baseline reports stalls over 1.5 refresh periods separately.
        # Acceptance uses 3.3 s at 60 Hz. Both modes allow only ms rounding.
        metrics[phase + "_stalls"] = sum(g > 25 for g in gaps)
    return metrics, not failed_phases(metrics), times


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", nargs="?", default="dual",
                        choices=["focus-pace", "switch", "appearance", "pace", "burst", "dual", "threshold", "perf", "pair", "cycle", "trial"])
    parser.add_argument("--repeat", type=int, default=1)
    scenes = parser.add_mutually_exclusive_group()
    scenes.add_argument("--settled", action="store_true", help="measure another five seconds without movement")
    scenes.add_argument("--mixed", action="store_true", help="measure dark, mixed and small surfaces")
    parser.add_argument("--load", action="store_true", help="include dual-screen load in cycle")
    args = parser.parse_args()
    if args.load and args.mode not in ("cycle", "trial"):
        parser.error("--load is only valid with cycle or trial")
    if (args.mixed or args.settled) and args.mode not in ("perf", "pair") and not args.load:
        parser.error("--mixed or --settled requires perf, pair or --load")
    if args.repeat < 1:
        parser.error("--repeat must be positive")
    os.chdir(ROOT)
    OUT.mkdir(parents=True, exist_ok=True)
    with exclusive():
        return run(args)


def run(args):
    source = digest(sorted(Path("Sources").glob("*.swift")))
    suite = digest(sorted(Path("Benchmarks").glob("*.swift")) + ["qa.py", "Benchmarks/gpu_energy.py"])
    def measure(mode, app=APP, brightness=40):
        name = "perf-mixed" if mode == "perf" and args.mixed else mode
        if mode == "perf" and args.settled:
            name = "perf-settled"
        previous = OUT / (name + ".json")
        started = time.monotonic()
        binary = None
        if mode in ("focus-pace", "switch", "appearance", "pace", "burst", "dual", "threshold", "perf"):
            pid, binary = installed(app, brightness=brightness)
            _, area, focus = current_settings(app)
            if mode not in ("perf", "focus-pace") and focus:
                raise ValueError("uniform display probes require page focus to be off")
            if mode not in ("perf", "focus-pace") and area != 10:
                raise ValueError("display probes require a 10% bright area threshold")
            if mode == "focus-pace":
                if not focus or brightness != 50 or area != 5:
                    raise ValueError("focus-pace requires page focus, brightness 50% and area 5%")
                exe = build("FocusPace", ["Benchmarks/Load.swift", "Benchmarks/PresentationClock.swift"],
                            True, flags=("-D", "FOCUS_PACE"))
                metrics, ok, samples = analyze_focus_pace(json.loads(output(exe, pid, timeout=30)))
            elif mode == "perf":
                metrics, ok, samples = performance(pid, mixed=args.mixed, settled=args.settled)
            elif mode in ("dual", "threshold"):
                exe = build("DualProbe", ["Benchmarks/DualProbe.swift"], True)
                if mode == "threshold":
                    metrics, ok, samples = analyze_threshold(json.loads(output(exe, "--threshold", timeout=45)), brightness)
                else:
                    metrics, ok, samples = analyze_dual(json.loads(output(exe, timeout=20)), brightness)
            elif mode in ("switch", "appearance", "pace", "burst"):
                exe = build("SwitchProbe", ["Benchmarks/SwitchProbe.swift", "Benchmarks/PresentationClock.swift"], True)
                if mode == "appearance":
                    metrics, ok, samples = analyze_appearance(json.loads(output(exe, "appearance", timeout=20)))
                elif mode in ("pace", "burst"):
                    metrics, ok, samples = measure_pace(exe, pid, burst=mode == "burst")
                else:
                    metrics, ok, samples = analyze_switch(json.loads(output(exe, timeout=20)), brightness)
            if installed(app, brightness=brightness, area=area, focus=focus) != (pid, binary):
                raise ValueError("Kage changed during capture")
        else:
            raise ValueError(mode)
        record = dict(mode=mode, source=source, binary=binary, suite=suite,
                      seconds=round(time.monotonic()-started, 3), metrics=metrics, passed=ok, samples=samples)
        record["brightness"] = brightness
        record["brightAreaPercent"] = area
        record["focusEnabled"] = focus
        if mode == "perf":
            record["mixed"] = args.mixed
            record["settled"] = args.settled
        print("PASS" if ok else "FAIL", mode, (binary or source)[:10], record["seconds"], "s", metrics)
        if previous.exists():
            old = json.loads(previous.read_text())
            if (old["suite"] == suite and old.get("brightness") == brightness
                    and old.get("brightAreaPercent") == area and old.get("focusEnabled") == focus):
                print("delta", {k: round(v-old["metrics"][k], 3) for k,v in metrics.items()
                                if v is not None and old["metrics"].get(k) is not None and v != old["metrics"][k]})
        data = json.dumps(record, indent=2) + "\n"
        (OUT / f"{name}-{time.time_ns()}.json").write_text(data)
        previous.write_text(data)
        return record

    passed = True
    brightness = current_brightness()
    if args.mode not in ("focus-pace", "perf", "pair", "pace", "burst", "appearance"):
        reference(brightness)
    with trial(brightness=brightness) if args.mode == "trial" else contextlib.nullcontext(APP) as app:
        for _ in range(args.repeat):
            if args.mode in ("pair", "perf"):
                brightness = current_brightness()
                if brightness == 100:
                    raise ValueError("performance test requires active dimming")
                on = measure("perf", brightness=brightness)
                passed &= on["passed"]
                if args.mode == "perf":
                    continue
                with trial(baseline=True, brightness=brightness):
                    off, _, raw = performance(None, mixed=args.mixed, settled=args.settled)
                if installed(brightness=brightness, area=on["brightAreaPercent"],
                             focus=on["focusEnabled"])[1] != on["binary"]:
                    raise ValueError("installed Kage changed during comparison")
                change = {k: round(on["metrics"][k] - v, 3) for k, v in off.items()
                          if v is not None and on["metrics"][k] is not None}
                path = OUT / f"pair-{time.time_ns()}.json"
                path.write_text(json.dumps(dict(on=on, off=dict(metrics=off, samples=raw),
                                                on_minus_off=change), indent=2) + "\n")
                print("ON - OFF", change, path.name)
                continue
            if args.mode not in ("cycle", "trial"):
                passed &= measure(args.mode, brightness=brightness)["passed"]
                if args.mode == "focus-pace" and not passed:
                    break
                continue
            # Preserve failures even when a later stage passes. Link the raw
            # numeric results to this run so the next iteration cannot replace them.
            started = time.monotonic()
            identity = installed(app, brightness=brightness)
            modes = ["dual", "switch", "appearance", "threshold"]
            if args.load:
                modes.append("perf")
            results = {}
            for mode in modes:
                results[mode] = measure(mode, app, brightness)
                if installed(app, brightness=brightness) != identity or results[mode]["binary"] != identity[1]:
                    raise ValueError("Kage changed between tests")
            failed = [mode for mode in modes if not results[mode]["passed"]]
            elapsed = round(time.monotonic() - started, 3)
            executable = app / "Contents/MacOS/Kage"
            report = dict(target=args.mode, binary=identity[1],
                          executable_sha256=hashlib.sha256(executable.read_bytes()).hexdigest(),
                          suite=suite, source=source, seconds=elapsed,
                          failed=failed, passed=not failed, results=results)
            path = OUT / f"cycle-{time.time_ns()}.json"
            path.write_text(json.dumps(report, indent=2) + "\n")
            print("FAIL" if failed else "PASS", "cycle", elapsed, "s", failed, path.name)
            passed &= not failed
    return 0 if passed else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print("INVALID:", error, file=sys.stderr)
        sys.exit(2)
