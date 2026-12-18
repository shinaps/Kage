"""Only exercise quick verdicts and scheduling. No access to the live display."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch

import qa
import quick


class QuickTests(unittest.TestCase):
    def setUp(self):
        settings = patch.object(qa, "current_settings", return_value=(50, 5, True))
        self.settings = settings.start()
        self.addCleanup(settings.stop)

    def test_diagnostic_is_not_a_release_run(self):
        times = [i * 1000 // 60 for i in range(102)]
        for phase in qa.FOCUS_PHASES:
            metrics, passed, _ = qa.analyze_focus_pace(times, quick_phase=phase)
            self.assertTrue(passed)
            self.assertEqual(metrics[f"{phase}_fps"], 60)
            self.assertFalse(qa.analyze_focus_pace(times[:40] + times[41:], quick_phase=phase)[1])
        with self.assertRaises(ValueError):
            qa.analyze_focus_pace(times)

    def test_early_gap_can_only_reject_a_motion(self):
        samples = [i * 1000 // 60 for i in range(102)]
        self.assertTrue(quick.motion_result(dict(times=samples, stoppedEarly=False), "single")[1])
        for dropped in (36, 65):
            trace = samples[:dropped] + samples[dropped + 1:80]
            metrics, passed, raw = quick.motion_result(dict(times=trace, stoppedEarly=True), "single")
            self.assertFalse(passed)
            self.assertEqual(metrics["at_ms"], samples[dropped - 1])
            self.assertNotIn("single_fps", metrics)
            self.assertEqual(raw, trace)
        for incomplete in (samples[:80], samples[:20] + samples[21:80],
                           samples[40:50] + samples[55:80], [0, 700, 300], samples):
            with self.assertRaises(ValueError):
                quick.motion_result(dict(times=incomplete, stoppedEarly=True), "single")

    def test_missing_repeated_and_one_bad_frame(self):
        rows = [[n, 0, -1, -1, 0, 0] for n in range(1, 7)]
        self.assertTrue(quick.analyze(rows)[1])
        for partial in [[], rows[:-1], rows + rows[-1:]]:
            with self.assertRaises(ValueError):
                quick.analyze(partial)
        rows[2] = [3, 1, 4, 8, 43, 18]
        metrics, passed, _ = quick.analyze(rows)
        self.assertFalse(passed)
        self.assertEqual(metrics["bad_frames"], 1)
        self.assertEqual(metrics["x"], 4)
        # A short run can disqualify a candidate but can never pass it.
        for count in range(1, 6):
            self.assertFalse(quick.analyze([[1, 1, 4, 8, 43, 18]] + rows[1:count])[1])

    def test_wake_requires_every_transition_including_the_first_paper_frame(self):
        rows = [[n, 0, -1, -1, 0, 0] for n in range(1, 11)]
        self.assertTrue(quick.analyze(rows, "wake")[1])
        for missing in range(len(rows)):
            with self.assertRaises(ValueError):
                quick.analyze(rows[:missing] + rows[missing + 1:], "wake")
        rows[1] = [2, 4, 1319, 1100, 43, 18]
        metrics, passed, _ = quick.analyze(rows, "wake")
        self.assertFalse(passed)
        self.assertEqual(metrics["first_bad_frame"], 2)

    def test_motion_checks_exact_resize_sequence(self):
        for case, count in (("motion", 12), ("bands", 36), ("darkBands", 37), ("grayBands", 36), ("compactBands", 36), ("layout", 21), ("panels", 19), ("widths", 23), ("rails", 16), ("gutter", 9), ("portrait", 16)):
            rows = [[n, 0, -1, -1, 0, 0] for n in range(1, count + 1)]
            self.assertTrue(quick.analyze(rows, case)[1])
            with self.assertRaises(ValueError):
                quick.analyze(rows[:3] + rows[4:] + [[count + 1, 0, -1, -1, 0, 0]], case)
            rows[3] = [4, 1, 700, 280, 43, 18]
            self.assertFalse(quick.analyze(rows, case)[1])

    def test_failure_history_and_build_identity(self):
        history = [dict(case="gray", status="fail", revision="old"),
                   dict(case="top", status="pass", revision="old"),
                   dict(case="gray", status="pass", revision="new")]
        self.assertEqual(quick.pending(history), [])
        self.assertEqual(quick.pending(history, "new"), ["top"])
        history.append(dict(case="gray", status="started", revision="new"))
        self.assertEqual(quick.pending(history), ["gray"])
        history.append(dict(case="top", status="pass", revision="new"))
        self.assertEqual(quick.pending(history, "old"), ["gray"])
        history.append(dict(case="gray", status="pass", revision="old"))
        self.assertEqual(quick.pending(history, "new"), ["gray"])

    @patch.object(quick, "CASES", ("top", "gray"))
    def test_confirm_stops_on_first_failure_and_does_not_retry_passes(self):
        with tempfile.TemporaryDirectory() as root, patch.object(quick, "LOG", Path(root)/"log"), \
             patch.object(quick, "revision", return_value="new"), patch.object(quick, "probe", return_value="probe"), \
             patch.object(qa, "installed", return_value=("123", "a")), patch.object(qa, "build"), \
             patch.object(quick.subprocess, "run"), patch.object(qa, "output") as output, contextlib.redirect_stdout(io.StringIO()):
            def run(case):
                return quick.run(SimpleNamespace(case=case, app=None, trial=False, edit=False))

            self.assertEqual(run("gate"), 1)
            self.assertEqual(run("pace"), 1)
            self.assertEqual(output.call_count, 0)
            quick.record(dict(case="gray", status="pass", revision="old"))
            quick.record(dict(case="top", status="fail", revision="new"))
            bad = [[i, 1, 23, 45, 43, 18] for i in range(1, 7)]
            output.return_value = json.dumps(bad)
            self.assertEqual(run("confirm"), 1)
            output.assert_called_once_with("probe", "top", timeout=10)
            self.assertEqual(run("gate"), 1)
            output.return_value = json.dumps([[i, 0, -1, -1, 0, 0] for i in range(1, 7)])
            self.assertEqual(run("failed"), 0)
            self.assertEqual(run("failed"), 0)
            self.assertEqual(output.call_count, 2)
            self.assertEqual(run("gate"), 1)
            self.assertEqual(run("confirm"), 0)
            self.assertEqual(output.call_count, 3)
            self.assertEqual(run("gate"), 0)
            with patch.object(quick, "CASES", ("top", "gray", "wake")):
                self.assertEqual(run("gate"), 1)
                self.assertEqual(run("pace"), 1)
                self.assertEqual(output.call_count, 3)

    def test_continuous_failure_queues_only_the_failed_phase(self):
        times = [i * 1000 // 60 for i in range(720)]
        del times[320]
        with tempfile.TemporaryDirectory() as root, patch.object(quick, "LOG", Path(root)/"log"), \
             patch.object(qa, "OUT", Path(root)), patch.object(quick, "revision", return_value="candidate"), \
             patch.object(quick, "probe"), patch.object(qa, "installed", return_value=("123", "binary")), \
             patch.object(qa, "output", return_value=json.dumps(times)) as output, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(quick.pace(qa.APP, "candidate"), 1)
            self.assertEqual(output.call_count, 1)
            self.assertEqual(quick.pending([json.loads(quick.LOG.read_text())]), ["dual"])
            self.settings.return_value = (50, 5, False)
            with self.assertRaises(ValueError):
                quick.pace(qa.APP, "candidate")
