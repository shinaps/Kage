#!/usr/bin/env python3
"""Reproduce one page-focus defect on the two 4K displays. Never starts the full suite."""
import time

START = time.monotonic()

import argparse
import contextlib
import json
import os
import statistics
from pathlib import Path
import subprocess
import sys

import qa

PIXELS = ("center", "gray", "top", "bottom", "meeting", "meetingGray", "meetingBlack", "letters", "document", "motion", "bands", "darkBands", "grayBands", "compactBands", "layout", "panels", "widths", "rails", "gutter", "portrait", "wake")
CASES = PIXELS + qa.FOCUS_PHASES
LOG = qa.OUT / "quick.jsonl"


def analyze(rows, case=None):
    if (not rows or any(len(row) != 6 or row[0] <= 0 or row[1] < 0 for row in rows)
            or any(a[0] >= b[0] for a, b in zip(rows, rows[1:]))):
        raise ValueError("missing or duplicate fixture frames")
    if case == "wake" and [row[0] for row in rows] != list(range(1, 11)):
        raise ValueError("did not observe both arrivals and releases on the second display")
    required = {"motion": 12, "bands": 36, "darkBands": 37, "grayBands": 36, "compactBands": 36, "layout": 21, "panels": 19, "widths": 23, "rails": 16, "gutter": 9, "portrait": 16}
    if case in required and [row[0] for row in rows] != list(range(1, required[case] + 1)):
        raise ValueError(f"did not observe every {case} frame")
    bad = [row for row in rows if row[1]]
    if not bad and len(rows) < 6:
        raise ValueError("not enough distinct fixture frames to pass")
    metrics = dict(frames=len(rows), bad_frames=len(bad))
    if bad:
        frame, errors, x, y, expected, actual = bad[0]
        metrics.update(first_bad_frame=frame, errors=errors, x=x, y=y, expected=expected, actual=actual)
    return metrics, not bad, rows


def motion_result(trace, key):
    samples = trace["times"]
    if trace["stoppedEarly"] is False:
        return qa.analyze_focus_pace(samples, quick_phase=key)
    # Draining callbacks can add timestamps beyond the cutoff, even filling
    # the gap that stopped the probe. A stopped trace can never certify fps.
    if samples and samples[0] < 600 and samples == sorted(samples):
        for a, b in zip(samples, samples[1:]):
            if b > 600 and a < 1600 and b - a > 17:
                return dict(first_gap_ms=b - a, at_ms=a, stopped_early=True), False, samples
    raise ValueError("stopped before confirming the presentation gap")


def pending(history, revision=None):
    # During editing, remember resolved defects even across builds. Before
    # full QA require evidence for every tracked case on this exact build.
    latest = {}
    for row in history:
        key = row["case"]
        latest.setdefault(key, None)
        if revision is None or revision == row["revision"]:
            latest[key] = row["status"]
    return [key for key, status in latest.items() if status != "pass"]


def record(row):
    with LOG.open("a") as f:
        print(json.dumps(row, separators=(",", ":")), file=f)


def probe(key):
    if key in PIXELS:
        return qa.build("FocusProbe", ["Benchmarks/FocusProbe.swift"], True)
    return qa.build("FocusPace", ["Benchmarks/Load.swift", "Benchmarks/PresentationClock.swift"],
                    True, flags=("-D", "FOCUS_PACE"))


def revision(app):
    qa.verify(app)
    return qa.digest([app / "Contents/MacOS/Kage", app / "Contents/Info.plist",
                      *map(Path, ("quick.py", "qa.py", "Benchmarks/FocusProbe.swift",
                                  "Benchmarks/Load.swift", "Benchmarks/PresentationClock.swift"))])


def check_settings():
    # Uniform trial helpers report launch overrides for non-installed
    # bundles. Read the shared defaults directly to detect mid-test edits.
    if qa.current_settings() != (50, 5, True):
        raise ValueError("focus settings changed")


def check_restored(original, app):
    restored = qa.installed(brightness=50, area=5, focus=True)
    if restored[1] != original[1] or (app == qa.APP and restored != original):
        raise ValueError("daily installation changed")


def pace(app, stamp):
    # Do not reuse the short diagnostic timeline as release evidence.
    exe = probe("single")
    original = qa.installed(brightness=50, area=5, focus=True)
    with qa.trial(brightness=50, focus_app=app) if app != qa.APP else contextlib.nullcontext():
        identity = qa.installed(app, brightness=50)
        for attempt in range(1, 4):
            rows = json.loads(qa.output(exe, identity[0], timeout=30))
            metrics, ok, _ = qa.analyze_focus_pace(rows)
            if qa.installed(app, brightness=50) != identity or stamp != revision(app):
                raise ValueError("candidate changed")
            check_settings()
            evidence = qa.OUT / f"continuous-{time.time_ns()}.json"
            evidence.write_text(json.dumps(dict(revision=stamp, attempt=attempt, metrics=metrics, rows=rows)))
            print(attempt, stamp[:10], metrics, evidence.name, flush=True)
            if not ok:
                for phase in qa.failed_phases(metrics):
                    record(dict(case=phase, revision=stamp, timestamp=time.time(),
                                status="fail", source=evidence.name))
                break
    check_restored(original, app)
    return int(not ok)


def run(args):
    history = [json.loads(line) for line in LOG.read_text().splitlines()] if LOG.exists() else []
    if args.case == "prepare":
        qa.build("Load", ["Benchmarks/Load.swift"], True)
        probe("center")
        probe("single")
        if args.edit:
            qa.trial_build(incremental=True)
        print(f"prepared in {time.monotonic()-START:.3f}s")
        return 0
    if args.case == "status":
        print("tracked", list(dict.fromkeys(row["case"] for row in history)), "pending", pending(history))
        # Report real edit turnaround. Cached reruns and batch timings
        # would hide build costs or count a batch once for each case.
        for mode in ("edit", "trial"):
            elapsed = [r["timing"]["total"] for r in history if r.get("mode") == mode
                       and r.get("rebuilt") and r.get("batch") == 1
                       and (mode == "edit" or r.get("command") in (*CASES, "failed"))
                       and "timing" in r][-20:]
            if elapsed:
                print(f"{mode} last {len(elapsed)} rebuilds: median {statistics.median(elapsed):.3f}s, "
                      f"max {max(elapsed):.3f}s, within 5s {sum(t <= 5 for t in elapsed)}/{len(elapsed)}")
        return 0
    if args.case == "failed" and not history:
        raise ValueError("no history, select a specific case first")
    failed = pending(history)
    if args.case == "failed" and not failed:
        print("No outstanding failures. Use gate to check candidate coverage.")
        return 0
    if args.edit or args.trial:
        mode = "edit" if args.edit else "trial"
        key = qa.OUT / (mode + ".key")
        cached = key.stat().st_mtime_ns if key.exists() else None
        app = qa.trial_build(incremental=args.edit)
        rebuilt = key.stat().st_mtime_ns != cached
    else:
        app = args.app or qa.APP
        mode = "installed" if app == qa.APP else "candidate"
        rebuilt = False
    if args.case in ("confirm", "gate", "pace") and (qa.OUT / "edit").resolve() in app.resolve().parents:
        raise ValueError("an incremental build cannot authorize full QA")
    if app != qa.APP and (not qa.supports_focus(app) or app.samefile(qa.APP)):
        raise ValueError("expected a separate focus-capable Kage bundle")
    stamp = revision(app)
    if args.case in ("confirm", "gate", "pace"):
        # A clean checkout or a newly added fixture has no local history.
        # Require all named reproductions before running continuous QA.
        keys = pending(history, stamp)
        seen = {row["case"] for row in history}
        keys.extend(case for case in CASES if case not in seen)
        if args.case == "pace" and not keys:
            return pace(app, stamp)
        if args.case in ("gate", "pace") or not keys:
            print("requires confirmation" if keys else "ready for full QA", keys)
            return int(bool(keys))
    else:
        keys = failed[:1] if args.case == "failed" else [args.case]
    if not set(keys).issubset(CASES):
        raise ValueError("unrecognized case in quick history")
    # Keep measurement separate from display capture and compile each
    # required helper just once for the entire confirmation pass.
    keys.sort(key=lambda key: (key not in failed, key in PIXELS))
    pixel_probe = probe("center") if any(key in PIXELS for key in keys) else None
    pace_probe = probe("single") if any(key in qa.FOCUS_PHASES for key in keys) else None
    check = qa.build("Load", ["Benchmarks/Load.swift"], True)
    prepared = time.monotonic()
    original = qa.installed(brightness=50, area=5, focus=True)
    results = []
    swap = app != qa.APP
    with qa.trial(brightness=50, focus_app=app, check=check) if swap else contextlib.nullcontext():
        pid, binary = qa.installed(app, brightness=50)
        if not swap:
            subprocess.run([check, "--check-only", pid], check=True, timeout=3)
        start = time.monotonic()
        for key in keys:
            entry = dict(case=key, revision=stamp, timestamp=time.time(), mode=mode, rebuilt=rebuilt)
            # Invalidate previous successes on interruption. Only publish a
            # verdict after rechecking the candidate and restoring daily use.
            record(dict(entry, status="started"))
            before = time.monotonic()
            if key in PIXELS:
                # Full-frame fixtures can outlast the turnaround target.
                # Keep reporting overruns and require every marker.
                timeout = 10
                metrics, ok, rows = analyze(json.loads(qa.output(pixel_probe, key, timeout=timeout)), key)
            else:
                trace = json.loads(qa.output(pace_probe, key, pid, timeout=8))
                metrics, ok, rows = motion_result(trace, key)
            measured = time.monotonic()
            check_settings()
            results.append(dict(entry, status="pass" if ok else "fail", metrics=metrics,
                                rows=rows, seconds=round(measured-before, 3)))
            if not ok:
                break
        if qa.installed(app, brightness=50) != (pid, binary) or revision(app) != stamp:
            raise ValueError("candidate changed")
        if keys[-1] in PIXELS or not ok:
            subprocess.run([check, "--check-only", pid], check=True, timeout=3)
    check_restored(original, app)
    end = time.monotonic()
    timing = dict(prepare=prepared-START, setup=start-prepared, probe=measured-start,
                  finish=end-measured, total=end-START)
    timing = {k: round(v, 3) for k, v in timing.items()}
    for result in results:
        record(dict(result, timing=timing, batch=len(results), command=args.case))
        print(result["case"], stamp[:10], result["status"], result["metrics"], result["seconds"])
    print(mode, "built" if rebuilt else "ready", timing, "OVER 5s" if args.case != "confirm" and end-START > 5 else "")
    return int(not ok)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", choices=(*CASES, "prepare", "failed", "confirm", "status", "gate", "pace"))
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--edit", action="store_true", help="incremental development build for single cases")
    group.add_argument("--trial", action="store_true", help="build and temporarily run the working sources")
    group.add_argument("--app", type=lambda x: Path(x).resolve(), help="temporarily run a signed candidate")
    args = parser.parse_args()
    if args.edit and args.case in ("confirm", "gate", "pace"):
        parser.error("use the actual candidate for confirmation")
    os.chdir(qa.ROOT)
    qa.OUT.mkdir(parents=True, exist_ok=True)
    with qa.exclusive():
        return run(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        sys.exit(2)
