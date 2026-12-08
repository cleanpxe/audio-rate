import csv
import json
import math
import random
import struct
import tempfile
import unittest
import wave
from pathlib import Path

try:
    import numpy as np  # noqa: F401
    HAVE_NUMPY = True
except ModuleNotFoundError:
    HAVE_NUMPY = False

RATE = 16000
H0 = 9_000_000_000_000


def synth_bundle(root: Path, seconds=200, line_hz=550.0, line_db=-40.0, clicks_s=(), breath_period_s=2.0,
                 clip_seconds=(), events=(), rr=None, name="TEST_2026-10-14_150000"):
    """Breath bursts (broadband noise, 0.8 s every breath_period_s) over a quiet floor, a steady trainer line,
    optional 100 ms clicks and fully clipped seconds. events = [(s, label)]; rr = [(arrival_s, rr_ms)]."""
    rng = random.Random(5)
    b = root / name; b.mkdir(parents=True)
    n = seconds * RATE; amp_line = 10 ** (line_db / 20) * 32768 * math.sqrt(2)
    x = []
    for i in range(n):
        t = i / RATE
        v = rng.gauss(0, 30)                                                           # floor ≈ −61 dBFS
        if (t % breath_period_s) < 0.8: v += rng.gauss(0, 3000)                         # breath ≈ −21 dBFS
        v += amp_line * math.sin(2 * math.pi * line_hz * t)
        if any(c <= t < c + 0.1 for c in clicks_s): v += rng.gauss(0, 20000)            # tap / cable knock
        if int(t) in clip_seconds: v = 32767 if (i % 2) else -32767
        x.append(max(-32768, min(32767, int(v))))
    with wave.open(str(b / "audio_A.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(struct.pack("<%dh" % n, *x))
    with (b / "events.csv").open("w", newline="") as f:
        wr = csv.writer(f); wr.writerow(["host_time_ns", "label", "note"])
        wr.writerow([H0, "recording_start", ""])
        for s, label in events: wr.writerow([H0 + int(s * 1e9), label, ""])
        wr.writerow([H0 + int((seconds - 0.5) * 1e9), "session_end", ""])
    with (b / "h10_rr.csv").open("w", newline="") as f:
        wr = csv.writer(f); wr.writerow(["arrival_host_ns", "hr", "rr_ms", "contact"])
        for s, ms in (rr or []): wr.writerow([H0 + int(s * 1e9), int(60000 / ms), ms, 1])
    (b / "metadata.json").write_text(json.dumps({
        "schema_version": 3, "bundle_id_local": name,
        "audio_anchor": {"host_time_ns": H0, "sample_time": 1, "sample_rate": float(RATE), "system_uptime_s": 1.0},
        "audio": {"file": "audio_A.wav", "frames_written": n, "duration_s": float(seconds), "buffers": 0, "dropouts": 0, "clipped_samples": 0}}))
    return b


@unittest.skipUnless(HAVE_NUMPY, "numpy not installed")
class CleanTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_trainer_line_is_found_per_step_and_notched(self):
        from eval.clean import clean_bundle
        b = synth_bundle(self.root, seconds=120, events=[(5, "stage_1_start")])
        r = clean_bundle(b, self.root / "out")
        self.assertAlmostEqual(r["lines_hz"]["stage_1"], 550.0, delta=3.0)
        gaps = [row for row in r["env20"] if 60 <= row["t"] < 110 and (row["t"] % 2.0) > 1.2]
        self.assertLess(sum(g["env_db"] for g in gaps) / len(gaps), sum(g["env_db_unnotched"] for g in gaps) / len(gaps) - 6)

    def test_short_clicks_go_and_breaths_stay(self):
        from eval.clean import clean_bundle
        b = synth_bundle(self.root, seconds=60, line_db=-90, clicks_s=(31.1, 41.1))     # clicks in the gaps
        r = clean_bundle(b, self.root / "out")
        at = lambda s: min(r["env20"], key=lambda row: abs(row["t"] - s))
        self.assertTrue(at(31.15)["spike_fixed"]); self.assertTrue(at(41.15)["spike_fixed"])
        breaths = [row for row in r["env20"] if 20 <= row["t"] < 50 and 0.2 < (row["t"] % 2.0) < 0.6]
        self.assertFalse(any(row["spike_fixed"] for row in breaths))

    def test_masks_land_on_the_marks(self):
        from eval.clean import clean_bundle
        b = synth_bundle(self.root, seconds=200, line_db=-90, clip_seconds=(150,),
                         events=[(10, "stage_1_start"), (50, "knock"), (100, "rpe_1")])
        r = clean_bundle(b, self.root / "out")
        at = lambda s: min(r["env20"], key=lambda row: abs(row["t"] - s))
        self.assertTrue(at(96)["rating"]); self.assertTrue(at(114)["rating"]); self.assertFalse(at(94)["rating"]); self.assertFalse(at(116)["rating"])
        self.assertTrue(at(49)["sync"]); self.assertFalse(at(53)["sync"])
        self.assertTrue(at(150.5)["clipped"]); self.assertFalse(at(149.5)["clipped"])

    def test_glitched_beats_are_rejected(self):
        from eval.clean import clean_bundle
        rr, t = [], 1.0
        for k in range(150):
            ms = 1600 if k == 70 else 800                                                # one missed beat
            t += ms / 1000; rr.append((t, ms))
        b = synth_bundle(self.root, seconds=130, line_db=-90, rr=rr)
        r = clean_bundle(b, self.root / "out")
        self.assertEqual(r["hr_rejected"], 1)
        hr = [row["hr_bpm"] for row in r["hr1"] if 20 <= row["t"] < 120]
        self.assertTrue(all(abs(v - 75.0) < 0.5 for v in hr))

    def test_cli_writes_signals_and_parameters_but_never_audio(self):
        from eval.clean import main
        b = synth_bundle(self.root, seconds=40, line_db=-90, events=[(5, "rest_start")], rr=[(1 + 0.8 * k, 800) for k in range(45)])
        out = self.root / "derived" / b.name / "clean"
        self.assertEqual(main([str(b), "--out", str(out)]), 0)
        names = sorted(p.name for p in out.iterdir())
        self.assertEqual(names, ["audio_env_1hz.csv", "audio_env_20hz.csv", "clean.json", "hr_1hz.csv"])
        params = json.loads((out / "clean.json").read_text())
        for k in ("band_hz", "notch_halfwidth_hz", "spike_db", "spike_ms", "rating_window_s", "sync_window_s", "clipped_fraction", "lines_hz", "bundle"):
            self.assertIn(k, params)
        self.assertFalse(any(p.suffix == ".wav" for p in out.iterdir()))


if __name__ == "__main__":
    unittest.main()
