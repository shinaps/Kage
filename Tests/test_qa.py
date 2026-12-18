"""Regression checks for the checker. Never touch the screen or launch Kage."""
import unittest
import tempfile
from pathlib import Path
from unittest.mock import patch

import qa


class ProbeVerdict(unittest.TestCase):
    def test_focus_pace_checks_every_phase_and_rejects_partial_runs(self):
        timeline = [i * 1000 // 60 for i in range(720)]
        self.assertTrue(qa.analyze_focus_pace(timeline)[1])
        startup = [timeline[0]] + timeline
        _, passed, raw = qa.analyze_focus_pace(startup)
        self.assertTrue(passed)
        self.assertEqual(raw, startup)
        slow = [t for t in range(0, 12000, 17) for _ in range(2)]
        self.assertFalse(qa.analyze_focus_pace(slow)[1])
        jitter = timeline.copy()
        jitter[100] += 2
        metrics, passed, _ = qa.analyze_focus_pace(jitter)
        self.assertEqual(metrics["single_fps"], 60)
        self.assertEqual(metrics["single_max_ms"], 18)
        self.assertFalse(passed)
        for phase in range(3):
            for offset in [36, 90, 233]:
                i = phase * 240 + offset
                self.assertFalse(qa.analyze_focus_pace(timeline[:i] + timeline[i+1:])[1])
        for partial in [[], timeline[40:], timeline[:-10], timeline[:30] + timeline]:
            with self.assertRaises(ValueError):
                qa.analyze_focus_pace(partial)

    def test_burst_requires_fast_reversals_and_complete_presentations(self):
        phases = [0]
        for i in range(25):
            phases.append(phases[-1] + (120 if i % 4 == 2 else 450))
        shown = list(range(0, phases[-1], 17))

        def check(times=phases, frames=shown):
            return qa.analyze_burst(dict(phases=times, presented=frames))

        self.assertTrue(check()[1])
        for i, name in [(1, "grow"), (3, "reverse"), (22, "reverse"), (24, "shrink")]:
            frames = [t for t in shown if abs(t - phases[i]) > 20]
            metrics, ok, _ = check(frames=frames)
            self.assertFalse(ok)
            self.assertEqual(metrics[name + "_stalls"], 1)
        self.assertFalse(check(phases[:3] + [t + 150 for t in phases[3:]],
                               list(range(0, phases[-1] + 150, 17)))[1])
        for times, frames in [(phases[:-1], shown), (phases, shown[:-5]),
                              (phases, shown[30:]), (phases, shown[:4] + shown)]:
            with self.assertRaises(ValueError):
                check(times, frames)

    def test_appearance_includes_open_and_closed_controls(self):
        # A missed or doubly shaded sheet must not change its phase.
        rows = [[17*i, 0, 0, 0, 255, 255, 255, 255, 92] if i//24 % 2 else
                [17*i, 0, 0, 92, 92, 92, 255, 255, 92] for i in range(13*24)]
        verdict = qa.analyze_appearance
        self.assertTrue(verdict(rows)[1])
        for frame, col, value in [(24, 4, 113), (24, 4, 70), (24, 5, 113), (26, 6, 113),
                                  (24, 7, 113), (48, 7, 113), (48, 4, 60), (49, 8, 40),
                                  (98, 1, 255), (99, 3, 62), (24, 3, 15)]:
            with self.subTest(frame=frame, col=col, value=value):
                broken = [r.copy() for r in rows]
                broken[frame][col] = value
                self.assertFalse(verdict(broken)[1])
        for i in (24, 30, 48, 53):
            self.assertFalse(verdict(rows[:i] + rows[i+1:])[1])
        for missing in [rows[48:], rows[:99] + rows[99:100] + rows[99:], rows[:-24]]:
            with self.assertRaises(ValueError):
                verdict(missing)

    def test_presentation_clock_rejects_pause(self):
        lost = qa.subprocess.CalledProcessError(1, "Load")
        for burst, scene in [(False, "small"), (True, "burst")]:
            with (patch("qa.build", return_value="Load"),
                  patch("qa.output", return_value="{}") as sample,
                  patch("qa.subprocess.run", side_effect=[None, lost]) as check):
                with self.assertRaises(qa.subprocess.CalledProcessError):
                    qa.measure_pace("probe", "123", burst=burst)
                self.assertEqual(check.call_count, 2)
                check.assert_called_with(["Load", "--check-only", "123"], check=True)
                sample.assert_called_once_with("probe", scene, timeout=25)

    def test_presentation_clock(self):
        data = {scene: {"phases": list(range(0, 7000, 500)), "presented": list(range(100, 6500, 20))}
                for scene in ("small", "large", "switch", "opening")}
        self.assertTrue(qa.analyze_pace(data)[1])
        data["opening"]["presented"].remove(500)
        result, ok, _ = qa.analyze_pace(data)
        self.assertFalse(ok)
        self.assertEqual(result["opening_open_max_ms"], 40)
        self.assertEqual(result["opening_close_stalls"], 0)
        data["opening"]["presented"].insert(20, 500)
        data["switch"]["presented"].remove(1000)
        result, ok, _ = qa.analyze_pace(data)
        self.assertFalse(ok)
        self.assertEqual(result["switch_shrink_stalls"], 1)
        self.assertEqual(result["switch_shrink_max_ms"], 40)
        self.assertEqual(result["switch_grow_stalls"], 0)
        data["small"]["presented"] = data["small"]["presented"][:-10]
        with self.assertRaises(ValueError):
            qa.analyze_pace(data)

    def test_whole_display_switch(self):
        rows = []
        for i in range(13 * 24):
            page = i // 24 % 2
            shaded = max(0, i - 3) // 24 % 2
            white, gray = (113, 35) if shaded else (255, 92)
            rows.append([i * 17, 0, 0, white, white if page else gray, gray, white])
        metrics, ok, _ = qa.analyze_switch(rows)
        self.assertTrue(ok)
        self.assertEqual(metrics["max_enter_ms"], 51)
        for index, column, wrong in [(5, 3, 113), (24, 4, 113), (28, 6, 255), (30, 5, 92)]:
            changed = [r.copy() for r in rows]
            changed[index][column] = wrong
            self.assertFalse(qa.analyze_switch(changed)[1])
        self.assertFalse(qa.analyze_switch(rows[:25] + rows[26:])[1])
        self.assertFalse(qa.analyze_switch(rows[:-24])[1])

    def test_exclusive(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(qa, "OUT", Path(directory)):
            with qa.exclusive(), self.assertRaises(ValueError), qa.exclusive():
                self.fail("second session allowed to overwrite trial")
            with qa.exclusive():
                pass

    def test_only_missing_pid_is_retried_at_launch(self):
        missing = qa.subprocess.CalledProcessError(1, "pgrep")
        with patch.object(qa, "output", side_effect=[missing, "123"]), patch.object(qa.time, "sleep"):
            self.assertEqual(qa.running_pid(True), "123")
        with patch.object(qa, "output", return_value="123\n456") as lookup, self.assertRaises(ValueError):
            qa.installed(starting=True)
        lookup.assert_called_once()
        for code, starting in [(1, False), (2, True), (1, True)]:
            error = qa.subprocess.CalledProcessError(code, "pgrep")
            with patch.object(qa, "output", side_effect=error) as lookup, \
                 patch.object(qa.time, "monotonic", side_effect=[0, 5]), \
                 self.assertRaises(qa.subprocess.CalledProcessError):
                qa.running_pid(starting)
            lookup.assert_called_once()

    def test_cancel_during_shutdown(self):
        # Cancel immediately after requesting shutdown. LaunchServices
        # must never get an open request before the old PID is gone.
        def send(pid, sig):
            if sig == qa.signal.SIGTERM:
                qa.signal.raise_signal(qa.signal.SIGHUP)
            else:
                raise ProcessLookupError

        with patch.object(qa, "focus_mode", return_value="optional"), patch.object(qa, "trial_build"), patch.object(qa, "build"), \
             patch.object(qa, "installed", return_value=("123", "old")), \
             patch.object(qa.subprocess, "run") as run, patch.object(qa.subprocess, "Popen") as spawn, \
             patch.object(qa.time, "sleep"), patch.object(qa.os, "kill", side_effect=send) as kill, \
             patch("builtins.print"), self.assertRaises(InterruptedError), qa.trial():
            self.fail("trial ran despite cancellation")
        self.assertEqual([c.args[1] for c in kill.call_args_list], [qa.signal.SIGTERM, 0, 0])
        spawn.assert_not_called()
        self.assertEqual(run.call_args_list[-2].args[0], ["open", "-g", qa.APP])


class DualVerdict(unittest.TestCase):
    def test_history_and_coverage(self):
        small = [255, 92, 92, 92]
        middle = [255, 255, 92, 92]
        held = [113, 113, 35, 35]
        large = [113, 113, 113, 35]
        phases = [(small, small), (middle, middle), (large, middle), (held, middle),
                  (held, large), (large, large), (small, held), (middle, large), (middle, held), (small, small)]
        rows = [[i, side, *values] for i, phase in enumerate(phases) for side, values in enumerate(phase)]
        self.assertTrue(qa.analyze_dual(rows)[1])
        # Either forgetting a held state or applying it to the second
        # display would give identical outputs at this middle layout.
        for index, wrong in [(0, [113, 92, 92, 92]), (6, middle), (7, held), (9, held), (14, held), (16, held), (19, large)]:
            with self.subTest(index=index):
                altered = rows.copy()
                altered[index] = rows[index][:2] + wrong
                self.assertFalse(qa.analyze_dual(altered)[1])
        for partial in [rows[:-1], [rows[1], *rows[1:]], [rows[0][:-1], *rows[1:]]]:
            with self.assertRaises(ValueError):
                qa.analyze_dual(partial)


    def test_threshold_needs_fresh_sheet_and_background_at_each_offset(self):
        rows = []
        for offset in range(17):
            for width in [720, 1040, 1152]:
                for side in range(2):
                    gray = ([7, 35] if width == 1152 else [29, 91])[side]
                    paper = 113 if width == 1152 else 255
                    rows.append([offset, width, side, paper, paper if width > 720 else gray,
                                 113 if width == 1152 else gray, gray])
        self.assertTrue(qa.analyze_threshold(rows)[1])
        for i, column, value in [(0, -1, 7), (3, -2, 113), (4, -1, 29), (101, -2, 35)]:
            altered = [row.copy() for row in rows]
            altered[i][column] = value
            self.assertFalse(qa.analyze_threshold(altered)[1])
        for partial in [rows[:-1], [rows[1], *rows[1:]], [rows[0][:-1], *rows[1:]]]:
            with self.assertRaises(ValueError):
                qa.analyze_threshold(partial)


class LoadVerdict(unittest.TestCase):
    def setUp(self):
        self.rows = [[t, t / 200, 61, t / 4, 77, 123 + 2.25 * t]
                     for t in (i / 4 for i in range(80))]

    @patch.object(qa, "focus_mode", return_value="optional")
    def test_default_and_saved_brightness(self, _mode):
        for settings, expected in [({}, 85), ({"strength": 60}, 40), ({"strength": 0}, 100),
                                   ({"strength": 78}, 30)]:
            with patch.object(qa.subprocess, "check_output", return_value=qa.plistlib.dumps(settings)):
                self.assertEqual(qa.current_brightness(), expected)

    @patch.object(qa, "focus_mode", return_value="optional")
    def test_numeric_preferences_and_trial_override(self, mode):
        for strength, area, expected in [("60", "10", (40, 10)), ("0", "100", (100, 95)),
                                         ("bad", "x", (85, 10)), (70, 2, (30, 5))]:
            with patch.object(qa, "preferences", return_value={"strength": strength, "brightAreaPercent": area}):
                self.assertEqual(qa.current_settings(), (*expected, True))
                self.assertEqual(qa.current_settings(Path("trial/Kage.app")), (expected[0], 10, False))

        mode.return_value = "always"
        with patch.object(qa, "preferences", return_value={"focusEnabled": False}):
            self.assertEqual(qa.current_settings(), (85, 10, True))
            self.assertEqual(qa.current_settings(Path("trial/Kage.app")), (85, 5, True))
        mode.return_value = "none"
        with patch.object(qa, "preferences", return_value={"focusEnabled": True}):
            self.assertEqual(qa.current_settings(), (85, 10, False))

    @patch.object(qa, "focus_mode", return_value="optional")
    def test_performance_delta_requires_same_area_and_focus(self, _mode):
        args = qa.argparse.Namespace(mode="perf", mixed=True, settled=False, repeat=1)
        settings = {"strength": 60}
        with tempfile.TemporaryDirectory() as tmp, patch.object(qa, "OUT", Path(tmp)), \
             patch.object(qa, "preferences", return_value=settings), \
             patch.object(qa, "installed", return_value=("123", "same")), \
             patch.object(qa, "performance", return_value=({"cpu": 1}, True, [])), \
             patch("builtins.print") as log:
            for area, focus, comparable in [(10, True, False), (5, True, False), (5, True, True),
                                            (5, False, False), (5, False, True)]:
                settings["focusEnabled"] = focus
                settings["brightAreaPercent"] = area
                log.reset_mock()
                self.assertEqual(qa.run(args), 0)
                self.assertEqual(any(c.args[0] == "delta" for c in log.call_args_list), comparable)

    def test_comparable_power(self):
        on, ok, _ = qa.summarize_load(self.rows, True)
        self.assertTrue(ok)
        for r in self.rows:
            r[1:3] = [None, None]
        off, _, _ = qa.summarize_load(self.rows, False)
        self.assertNotIn("peak_mib", off)
        for phase in ("still", "scroll", "move", "tiny"):
            self.assertEqual(on[phase + "_cpu"], 0.5)
            self.assertNotIn(phase + "_cpu", off)
            self.assertEqual(on[phase + "_gpu_watts"], 2.25)
            self.assertEqual(off[phase + "_gpu_watts"], 2.25)
            self.assertEqual(off[phase + "_windowserver"], 25)

    def test_settled_separates_initial_search_and_still_frame(self):
        rows = [[t, t / 200 + max(0, min(5, t - 5)) / 100, 61, t / 4, 77, 123 + 2.25 * t]
                for t in (i / 4 for i in range(100))]
        metrics, ok, _ = qa.summarize_load(rows, True, settled=True)
        self.assertFalse(ok)
        self.assertEqual(metrics["still_cpu"], 0.5)
        self.assertEqual(metrics["settled_cpu"], 1.5)
        self.assertEqual(metrics["scroll_cpu"], 0.5)
        with self.assertRaises(ValueError):
            qa.summarize_load(self.rows, True, settled=True)

    def test_mixed_covers_all_four_phases(self):
        metrics, ok, _ = qa.summarize_load(self.rows, True, mixed=True)
        self.assertTrue(ok)
        for name in ("idle", "dark", "mixed", "partial"):
            self.assertEqual(metrics[name + "_gpu_watts"], 2.25)
        self.assertNotIn("move_gpu", metrics)
        for row in self.rows:
            row[1] = 0.02 * row[0]
        self.assertFalse(qa.summarize_load(self.rows, True, mixed=True)[1])

    def test_counter_gaps_do_not_create_a_power_saving(self):
        self.rows[9][-1] = None
        self.rows[29][-1] = 0
        metrics, _, _ = qa.summarize_load(self.rows, True)
        self.assertIsNone(metrics["still_gpu_watts"])
        self.assertIsNone(metrics["scroll_gpu_watts"])
        self.assertEqual(metrics["move_gpu_watts"], 2.25)

    def test_small_animation_is_required(self):
        with self.assertRaises(ValueError):
            qa.summarize_load(self.rows[:60], False)
        self.rows[-1][1] += 1
        self.assertFalse(qa.summarize_load(self.rows, True)[1])

    def test_baseline_restores_on_failure(self):
        with patch.object(qa, "trial_build") as build, patch.object(qa, "build"), \
             patch.object(qa, "installed", return_value=("123", "old")), \
             patch.object(qa.subprocess, "run") as run, patch.object(qa.subprocess, "Popen") as spawn, \
             patch.object(qa.time, "sleep"), patch.object(qa.os, "kill", side_effect=[
                 None, ProcessLookupError, ProcessLookupError]), patch("builtins.print"), \
             self.assertRaisesRegex(ValueError, "fixture"), qa.trial(baseline=True):
            raise ValueError("fixture")
        build.assert_not_called()
        spawn.assert_not_called()
        self.assertEqual(run.call_args_list[-2].args[0], ["open", "-g", qa.APP])
