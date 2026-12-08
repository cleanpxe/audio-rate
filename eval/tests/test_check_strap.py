import csv
import json
import random
import struct
import tempfile
import unittest
import wave
from pathlib import Path

from eval.check_strap import rr_coverage, continuity, drift, ecg_offset_vs_audio, main
from eval.tests.test_check_capture import make_bundle

HOST0 = 170_000_000_000_000


def strap_bundle(root, **kw):
    """A schema-2 bundle whose audio anchor is the strap's host0 so ECG-vs-audio offsets are meaningful."""
    seconds = kw.get("seconds", 60)
    rate = 48000
    frames = int(seconds * rate)
    b = make_bundle(root, rate=rate, frames=frames, imu={"hz": 100.0, "start_ns": HOST0, "seconds": float(seconds)},
                    strap={"seconds": seconds, **{k: v for k, v in kw.items() if k != "seconds"}})
    md = json.loads((b / "metadata.json").read_text())
    md["audio_anchor"] = {"host_time_ns": HOST0, "sample_time": 12345, "sample_rate": float(rate), "system_uptime_s": 170000.0}
    md["audio"]["duration_s"] = float(seconds)
    (b / "metadata.json").write_text(json.dumps(md))
    if kw.get("ecg_spike_at_s") is not None:
        samples = [0] * frames
        samples[int(kw["ecg_spike_at_s"] * rate)] = 20000
        with wave.open(str(b / "audio_A.wav"), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
            w.writeframes(struct.pack("<%dh" % frames, *samples))
    return b


R_SHAPE = (0.05, 0.2, 0.6, 1.0, 0.5, 0.15, 0.0)   # samples around the R peak at 130 Hz: an upstroke of 0.4 r per sample


def rewrite_ecg(b, bpm=75.0, r_uv=1150.0, first_beat_s=0.3, clap_at_s=None, clap_uv=-950.0, seed=5):
    """Replace h10_ecg.csv's values with a heartbeat: R waves every 60/bpm s (largest step ≈ 0.5 r ≈ 575 µV, near
    P03's 573 µV R-wave step), 20 µV noise, and optionally the electrode-clap artifact: a 4-sample dip of clap_uv
    (P03, 10-14: a −950 µV dip)."""
    rows = list(csv.reader((b / "h10_ecg.csv").open()))
    header, data = rows[0], rows[1:]
    hz = 130.0; rng = random.Random(seed); beat = 60.0 / bpm; half = len(R_SHAPE) // 2
    beats = set()
    k = 0
    while first_beat_s + k * beat < len(data) / hz + 1:
        beats.add(round((first_beat_s + k * beat) * hz)); k += 1
    clap_i = round(clap_at_s * hz) if clap_at_s is not None else None
    out = []
    for i, (arr, pol, _) in enumerate(data):
        v = 100.0 + rng.gauss(0, 20)
        for d in range(-half, half + 1):
            if i - d in beats: v += r_uv * R_SHAPE[d + half]
        if clap_i is not None and clap_i <= i < clap_i + 4: v += clap_uv
        out.append([arr, pol, round(v, 1)])
    with (b / "h10_ecg.csv").open("w", newline="") as f:
        w = csv.writer(f); w.writerow(header); w.writerows(out)
    return b


class CheckStrapTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_good_bundle_passes_all_three(self):
        b = strap_bundle(self.root, seconds=60)
        self.assertEqual(rr_coverage(b)["fraction"], 1.0)
        self.assertLess(continuity(b, "h10_ecg.csv", 130.0)["max_gap_s"], 0.01)
        self.assertLess(abs(drift(b, "h10_ecg.csv")["drift_ms"]), 0.5)
        self.assertEqual(main([str(b)]), 0)

    def test_rr_coverage_below_threshold_fails(self):
        b = strap_bundle(self.root, seconds=60, rr_frac=0.9)
        self.assertAlmostEqual(rr_coverage(b)["fraction"], 0.9, places=2)
        self.assertEqual(main([str(b)]), 1)

    def test_ecg_gap_fails_test_7(self):
        b = strap_bundle(self.root, seconds=60, gap_s=2.0)
        self.assertAlmostEqual(continuity(b, "h10_ecg.csv", 130.0)["max_gap_s"], 2.0 + 1 / 130, places=2)
        self.assertEqual(main([str(b)]), 1)

    def test_drift_is_measured_and_the_ppm_bar_applies(self):
        b = strap_bundle(self.root, seconds=60, drift_ms=80.0)          # 1 333 ppm: a broken clock
        self.assertAlmostEqual(drift(b, "h10_ecg.csv")["drift_ms"], 80.0, delta=2.0)
        self.assertEqual(main([str(b)]), 1)
        b2 = strap_bundle(self.root.joinpath("two"), seconds=60, drift_ms=1.0)   # 17 ppm: a real H10
        self.assertAlmostEqual(drift(b2, "h10_ecg.csv")["slope_ppm"], 16.7, delta=2.0)
        self.assertEqual(main([str(b2)]), 0)

    def test_small_drift_over_a_short_run_still_fails_when_the_rate_is_high(self):
        b = strap_bundle(self.root, seconds=60, drift_ms=10.0)          # 10 ms would have passed a 50 ms bar; 167 ppm does not
        self.assertEqual(main([str(b)]), 1)
        self.assertEqual(main([str(b), "--drift-max-ppm", "200"]), 0)

    def test_long_run_at_a_real_ppm_passes_where_a_ms_bar_failed(self):
        b = strap_bundle(self.root, seconds=600, drift_ms=12.0)         # 20 ppm over 10 min; E1007-1 was −23 ppm over 48 min
        d = drift(b, "h10_ecg.csv")
        self.assertAlmostEqual(d["slope_ppm"], 20.0, delta=1.0)
        self.assertEqual(main([str(b)]), 0)

    def test_acc_startup_transient_is_reported_and_excluded(self):
        b = strap_bundle(self.root, seconds=60, acc_startup_jumps=8)
        c = continuity(b, "h10_acc.csv", 100.0)
        self.assertEqual(c["startup_trimmed"], 8)
        self.assertAlmostEqual(c["startup_s"], 8 * 1.242, delta=0.01)
        self.assertLess(c["max_gap_s"], 0.02)
        self.assertLess(abs(drift(b, "h10_acc.csv")["drift_ms"]), 1.0)
        self.assertEqual(main([str(b)]), 0)

    def test_gap_after_the_startup_window_still_fails(self):
        b = strap_bundle(self.root, seconds=60, gap_s=2.0)     # gap at 30 s, well after start-up
        self.assertEqual(continuity(b, "h10_ecg.csv", 130.0)["startup_trimmed"], 0)
        self.assertEqual(main([str(b)]), 1)

    def test_ecg_offset_vs_audio_is_reported(self):
        b = strap_bundle(self.root, seconds=10, ecg_spike_at_s=4.0)
        e = ecg_offset_vs_audio(b)
        self.assertTrue(e["found"])
        self.assertLess(abs(e["offset_ms"]), 20.0)
        self.assertEqual(e["search"], "loudest_impulse")

    def _with_distractor_and_marks(self, marks, seconds=60, clap_s=4.0, distractor_s=40.0):
        """The electrode clap at clap_s plus a louder, unrelated bang at distractor_s (a dropped bottle, E1007-1: a
        transient 38 min in); `marks` = [(s, label)] written to events.csv."""
        b = strap_bundle(self.root, seconds=seconds, ecg_spike_at_s=clap_s)
        rate = 48000; frames = seconds * rate; samples = [0] * frames
        samples[int(clap_s * rate)] = 20000; samples[int(distractor_s * rate)] = 32000
        with wave.open(str(b / "audio_A.wav"), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
            w.writeframes(struct.pack("<%dh" % frames, *samples))
        with (b / "events.csv").open("w", newline="") as f:
            w = csv.writer(f); w.writerow(["host_time_ns", "label", "note"])
            w.writerow([HOST0, "recording_start", ""])
            for t, label in marks:
                w.writerow([HOST0 + int(t * 1e9), label, ""])
            w.writerow([HOST0 + int((seconds - 1) * 1e9), "session_end", ""])
        return b

    def test_without_a_mark_the_louder_bang_wins_and_no_ecg_step_is_near_it(self):
        b = self._with_distractor_and_marks([])
        e = ecg_offset_vs_audio(b)
        self.assertEqual(e["search"], "loudest_impulse")
        self.assertEqual(e["audio_sample"], 40 * 48000)

    def test_clap_mark_narrows_the_search_to_one_second_around_it(self):
        b = self._with_distractor_and_marks([(1.0, "sync_start"), (4.3, "clap")])
        e = ecg_offset_vs_audio(b)
        self.assertEqual(e["search"], "clap_mark")
        self.assertEqual(e["audio_sample"], 4 * 48000)
        self.assertTrue(e["found"]); self.assertLess(abs(e["offset_ms"]), 20.0)

    def test_an_r_wave_near_the_audio_impulse_is_not_taken_for_the_clap(self):
        # P03, 2026-10-14: no electrode artifact within ±500 ms; the script reported an R wave (573 µV at +272 ms)
        b = rewrite_ecg(strap_bundle(self.root, seconds=10, ecg_spike_at_s=4.0))
        e = ecg_offset_vs_audio(b)
        self.assertFalse(e["found"])
        self.assertTrue(e["qrs"]["rhythm"]); self.assertGreater(e["qrs"]["beats_masked"], 5)
        self.assertIn("no electrode artifact", e["reason"])

    def test_a_clap_dip_among_heartbeats_is_found_at_the_audio_impulse(self):
        b = rewrite_ecg(strap_bundle(self.root, seconds=10, ecg_spike_at_s=4.0), clap_at_s=4.0)
        e = ecg_offset_vs_audio(b)
        self.assertTrue(e["found"]); self.assertLess(abs(e["offset_ms"]), 20.0)
        self.assertGreater(e["jerk_uv"], 800.0)

    def test_without_a_heartbeat_any_step_still_counts(self):
        # the flat synthetic ECG of the older tests has no rhythm, so nothing is masked and no bar applies
        e = ecg_offset_vs_audio(strap_bundle(self.root, seconds=10, ecg_spike_at_s=4.0))
        self.assertTrue(e["found"]); self.assertFalse(e["qrs"]["rhythm"])

    def test_ecg_side_finds_a_clap_away_from_the_audio_impulse(self):
        # P03, 2026-10-14: the audio transient (probably the knock) and the electrode artifact were ~1.75 s apart
        b = self._with_distractor_and_marks([(1.0, "sync_start"), (6.0, "clap")], seconds=20, clap_s=6.0, distractor_s=18.0)
        e = ecg_offset_vs_audio(rewrite_ecg(b, clap_at_s=4.25))
        self.assertFalse(e["found"])                                   # nothing but R waves within ±500 ms of the audio
        s = e["ecg_side"]
        self.assertEqual(s["search"], "sync_start_window"); self.assertTrue(s["found"])
        self.assertAlmostEqual(s["offset_from_audio_ms"], -1750.0, delta=20.0)
        self.assertFalse(s["same_event"])

    def test_ecg_side_agrees_when_audio_and_ecg_catch_the_same_clap(self):
        b = self._with_distractor_and_marks([(1.0, "sync_start"), (6.0, "clap")], seconds=20, clap_s=6.0, distractor_s=18.0)
        e = ecg_offset_vs_audio(rewrite_ecg(b, clap_at_s=6.0))
        self.assertTrue(e["found"]); self.assertTrue(e["ecg_side"]["same_event"])
        self.assertLess(abs(e["ecg_side"]["offset_from_audio_ms"]), 20.0)

    def test_ecg_side_uses_the_clap_mark_without_a_sync_start(self):
        b = self._with_distractor_and_marks([(6.0, "clap")], seconds=20, clap_s=6.0, distractor_s=18.0)
        e = ecg_offset_vs_audio(rewrite_ecg(b, clap_at_s=6.4))
        self.assertEqual(e["ecg_side"]["search"], "clap_mark"); self.assertTrue(e["ecg_side"]["found"])

    def test_no_marks_no_ecg_side_search(self):
        e = ecg_offset_vs_audio(strap_bundle(self.root, seconds=10, ecg_spike_at_s=4.0))
        self.assertIsNone(e["ecg_side"])

    def test_sync_start_alone_searches_the_thirty_seconds_after_it(self):
        b = self._with_distractor_and_marks([(1.0, "sync_start")])      # E1007-1: sync_start marked, no knock or clap marks
        e = ecg_offset_vs_audio(b)
        self.assertEqual(e["search"], "sync_start_window")
        self.assertEqual(e["audio_sample"], 4 * 48000)
        self.assertTrue(e["found"]); self.assertLess(abs(e["offset_ms"]), 20.0)


if __name__ == "__main__":
    unittest.main()
