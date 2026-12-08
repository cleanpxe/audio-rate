import csv
import json
import struct
import tempfile
import unittest
import wave
from pathlib import Path

try:
    import numpy, matplotlib  # noqa: F401
    HAVE_PLOT = True
except ModuleNotFoundError:
    HAVE_PLOT = False

from eval.tests.test_check_capture import make_bundle

HOST0 = 170_000_000_000_000


def bundle_with_events(root):
    rate, secs = 48000, 30
    b = make_bundle(root, rate=rate, frames=secs * rate, imu={"hz": 100.0, "start_ns": HOST0, "seconds": float(secs)},
                    strap={"seconds": secs})
    b = b.rename(root / "P98_2026-10-03")
    md = json.loads((b / "metadata.json").read_text())
    md["audio_anchor"] = {"host_time_ns": HOST0, "sample_time": 0, "sample_rate": float(rate), "system_uptime_s": 1.0}
    (b / "metadata.json").write_text(json.dumps(md))
    with (b / "events.csv").open("w", newline="") as f:
        w = csv.writer(f); w.writerow(["host_time_ns", "label", "note"])
        w.writerow([HOST0, "recording_start", ""]); w.writerow([HOST0 + int(5e9), "stage_2_start", ""])
        w.writerow([HOST0 + int(28e9), "session_end", ""])
    return b


@unittest.skipUnless(HAVE_PLOT, "numpy + matplotlib not installed")
class PlotAssignment1Tests(unittest.TestCase):
    def test_writes_pair_and_overview_with_code_only_in_names(self):
        from eval.plot_assignment1 import main
        with tempfile.TemporaryDirectory() as d:
            b = bundle_with_events(Path(d))
            out = Path(d) / "figs"
            self.assertEqual(main([str(b), "--offset-s", "2", "--duration-s", "5", "--out", str(out)]), 0)
            names = sorted(p.name for p in out.iterdir())
            self.assertEqual(names, ["pair_stage_2_start_2s.png", "session_overview.png"])
            for p in out.iterdir():
                self.assertGreater(p.stat().st_size, 10_000)

    def test_missing_event_exits_with_the_available_labels(self):
        from eval.plot_assignment1 import main
        with tempfile.TemporaryDirectory() as d:
            b = bundle_with_events(Path(d))
            with self.assertRaises(SystemExit) as cm:
                main([str(b), "--event", "bout_start", "--out", str(Path(d) / "figs")])
            self.assertIn("stage_2_start", str(cm.exception))

    def test_start_s_overrides_event(self):
        from eval.plot_assignment1 import main
        with tempfile.TemporaryDirectory() as d:
            b = bundle_with_events(Path(d))
            out = Path(d) / "figs"
            self.assertEqual(main([str(b), "--start-s", "3", "--duration-s", "4", "--no-overview", "--out", str(out)]), 0)
            self.assertEqual([p.name for p in out.iterdir()], ["pair_3s.png"])


@unittest.skipUnless(HAVE_PLOT, "numpy + matplotlib not installed")
class ClipHrAxisTests(unittest.TestCase):
    def test_one_bad_beat_does_not_set_the_axis(self):
        import numpy as np
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        from eval.plot_assignment1 import clip_hr_axis
        t = np.arange(200, dtype=float)
        bpm = np.full(200, 160.0) + np.sin(t / 10) * 4
        bpm[50] = 80.0   # a missed beat read as 80 bpm
        fig, ax = plt.subplots()
        ax.plot(t, bpm)
        clip_hr_axis(ax, t, bpm)
        lo, hi = ax.get_ylim()
        self.assertGreater(lo, 150)
        self.assertLess(hi, 170)
        self.assertTrue(any("off-scale" in txt.get_text() for txt in ax.texts))
        plt.close(fig)

    def test_a_whole_session_ramp_stays_on_scale(self):
        """09-29 overview bug: a session-median rule clipped rest and the stage-2 peak as 1 605 'bad' beats."""
        import numpy as np
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        from eval.plot_assignment1 import clip_hr_axis
        t = np.arange(3000, dtype=float)
        bpm = np.concatenate([np.full(500, 62.0), np.linspace(62, 175, 1500), np.linspace(175, 95, 1000)])
        bpm[1200] = bpm[1200] / 2   # one missed beat
        fig, ax = plt.subplots()
        ax.plot(t, bpm)
        clip_hr_axis(ax, t, bpm)
        lo, hi = ax.get_ylim()
        self.assertLess(lo, 62)
        self.assertGreater(hi, 175)
        self.assertTrue(any(txt.get_text().startswith("1 beat off-scale") for txt in ax.texts))
        plt.close(fig)


@unittest.skipUnless(HAVE_PLOT, "numpy + matplotlib not installed")
class PlotNoiseTests(unittest.TestCase):
    def test_writes_both_figures_and_finds_an_injected_line(self):
        import io, contextlib
        import numpy as np
        from eval.plot_noise import main
        with tempfile.TemporaryDirectory() as d:
            b = bundle_with_events(Path(d))
            # add a rest step and a 300 Hz line so the step panel and the line finder have something to see
            with (b / "events.csv").open("w", newline="") as f:
                w = csv.writer(f); w.writerow(["host_time_ns", "label", "note"])
                w.writerow([HOST0, "recording_start", ""]); w.writerow([HOST0 + int(1e9), "rest_start", ""])
                w.writerow([HOST0 + int(12e9), "stage_2_start", ""]); w.writerow([HOST0 + int(29e9), "session_end", ""])
            rate, n = 48000, 30 * 48000
            t = np.arange(n) / rate
            x = 80 * np.random.randn(n) + 600 * np.sin(2 * np.pi * 300 * t) * (t >= 12)
            x += 6000 * (np.sin(2 * np.pi * t / 2.0) > 0.6) * (t >= 12) * np.random.randn(n)
            with wave.open(str(b / "audio_A.wav"), "wb") as w:
                w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
                w.writeframes(np.clip(x, -32767, 32767).astype("<i2").tobytes())
            out = Path(d) / "figs"
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                self.assertEqual(main([str(b), "--out", str(out)]), 0)
            self.assertEqual(sorted(p.name for p in out.iterdir()), ["noise_audio.png", "noise_strap.png"])
            self.assertRegex(buf.getvalue(), r"strongest feature in the stage-2 gaps, 150–600 Hz: 3\d\d Hz, (1[0-9]|[2-9][0-9])\.\d dB")
            self.assertIn("quietest 10 s:", buf.getvalue())
