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

    def test_confirm_stops_on_first_failure_and_does_not_retry_passes(self):
        with tempfile.TemporaryDirectory() as root, patch.object(quick, "LOG", Path(root)/"log"), \
             patch.object(quick, "revision", return_value="new"), patch.object(quick, "probe", return_value="probe"), \
             patch.object(qa, "installed", return_value=("123", "a")), patch.object(qa, "build"), \
             patch.object(quick.subprocess, "run"), patch.object(qa, "output") as output, contextlib.redirect_stdout(io.StringIO()):
            def run(case):
                return quick.run(SimpleNamespace(case=case, app=None, trial=False, edit=False))

            with self.assertRaises(ValueError):
                run("gate")
            quick.record(dict(case="gray", status="pass", revision="old"))
            quick.record(dict(case="top", status="fail", revision="new"))
            bad = [[i, 1, 23, 45, 43, 18] for i in range(1, 7)]
            output.return_value = json.dumps(bad)
            self.assertEqual(run("confirm"), 1)
            output.assert_called_once_with("probe", "top", timeout=5)
            self.assertEqual(run("gate"), 1)
            output.return_value = json.dumps([[i, 0, -1, -1, 0, 0] for i in range(1, 7)])
            self.assertEqual(run("failed"), 0)
            self.assertEqual(run("failed"), 0)
            self.assertEqual(output.call_count, 2)
            self.assertEqual(run("gate"), 1)
            self.assertEqual(run("confirm"), 0)
            self.assertEqual(output.call_count, 3)
            self.assertEqual(run("gate"), 0)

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
