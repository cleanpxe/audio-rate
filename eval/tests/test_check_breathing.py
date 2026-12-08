import csv
import json
import math
import random
import tempfile
import unittest
from pathlib import Path

from eval.check_breathing import breathing_by_step, edr_rate, acc_rate, main
from eval.tests.test_check_capture import GOOD_READBACKS

HOST0 = 7_000_000_000_000
ECG_HZ, ACC_HZ = 130.0, 100.0


def _write(path, header, rows):
    with path.open("w", newline="") as f:
        w = csv.writer(f); w.writerow(header); w.writerows(rows)


def _packet_arrival(i, hz, per_packet, latency_s=0.6):
    """The H10 sends samples in packets: every sample in a packet shares the arrival time of its last one."""
    last = (i // per_packet + 1) * per_packet - 1
    return HOST0 + int((last / hz + latency_s) * 1e9)


def make_breathing_bundle(root: Path, steps, name="TEST_2026-10-11_120000", hr_bpm=70.0, seed=3, packetised=True):
    """steps = [(label, seconds, breaths_per_min[, hr_bpm])]. ECG: R-peaks at the step's hr_bpm (default: the
    argument) whose amplitude is modulated by breathing (EDR) and whose RR interval sways with it (RSA); ACC: z axis
    sways with chest expansion plus a 1.5 Hz pedalling shake and noise."""
    b = root / name; b.mkdir(parents=True)
    rng = random.Random(seed)
    ecg, acc, events = [], [], [(HOST0, "recording_start", "")]
    t = 0.0; next_beat = 0.0
    boundaries = []
    for st in steps:
        label, seconds, br = st[:3]; hr = st[3] if len(st) > 3 else hr_bpm
        boundaries.append((t, t + seconds, br, hr)); events.append((HOST0 + int(t * 1e9), label, "")); t += seconds
    total = t
    events.append((HOST0 + int(total * 1e9), "session_end", ""))
    def br_at(tt):
        for a, z, br, _ in boundaries:
            if a <= tt < z: return br
        return boundaries[-1][2]
    def hr_at(tt):
        for a, z, _, hr in boundaries:
            if a <= tt < z: return hr
        return boundaries[-1][3]
    # ECG
    n = int(total * ECG_HZ); phase = 0.0
    beat_times = []; tt = 0.0
    while tt < total:
        beat_times.append(tt)
        f = br_at(tt) / 60.0
        tt += 60.0 / hr_at(tt) * (1 + 0.05 * math.sin(2 * math.pi * f * tt))   # RSA: ±5 % RR sway
    bi = 0
    for i in range(n):
        tt = i / ECG_HZ; f = br_at(tt) / 60.0
        phase += 2 * math.pi * f / ECG_HZ
        v = 20 * rng.gauss(0, 1) + 60 * math.sin(phase)                        # baseline wander with breathing
        while bi < len(beat_times) and beat_times[bi] < tt - 0.05: bi += 1
        if bi < len(beat_times) and abs(beat_times[bi] - tt) <= 0.5 / ECG_HZ:
            v += 800 * (1 + 0.15 * math.sin(phase))                             # EDR: R amplitude ±15 %
        polar = HOST0 + int(tt * 1e9)
        arrival = _packet_arrival(i, ECG_HZ, 73) if packetised else polar
        ecg.append((arrival, polar, round(v, 1)))
    _write(b / "h10_ecg.csv", ["arrival_host_ns", "polar_ts_ns", "uv"], ecg)
    # ACC (mg): gravity on z, breathing sway, pedalling shake
    m = int(total * ACC_HZ); phase = 0.0
    for i in range(m):
        tt = i / ACC_HZ; f = br_at(tt) / 60.0 / ACC_HZ            # cycles per sample
        phase += 2 * math.pi * f
        z = 980 + 12 * math.sin(phase) + 25 * math.sin(2 * math.pi * 1.5 * tt) + rng.gauss(0, 3)
        polar = HOST0 + int(tt * 1e9)
        arrival = _packet_arrival(i, ACC_HZ, 36) if packetised else polar
        acc.append((arrival, polar, round(rng.gauss(0, 3), 1), round(rng.gauss(0, 3), 1), round(z, 1)))
    _write(b / "h10_acc.csv", ["arrival_host_ns", "polar_ts_ns", "x_mg", "y_mg", "z_mg"], acc)
    _write(b / "events.csv", ["host_time_ns", "label", "note"], events)
    md = {"schema_version": 3, "bundle_id_local": name, "readbacks": dict(GOOD_READBACKS), "faults": [],
          "audio_anchor": {"host_time_ns": HOST0, "sample_time": 1, "sample_rate": 48000.0, "system_uptime_s": 1.0},
          "audio": {"file": "audio_A.wav", "frames_written": 0, "duration_s": total, "buffers": 0, "dropouts": 0, "clipped_samples": 0},
          "strap": {"files": ["h10_rr.csv", "h10_ecg.csv", "h10_acc.csv"], "ecg": {"chosen": {"sample_rate": 130}}, "acc": {"chosen": {"sample_rate": 100}}},
          "session": {"participant_code": "TEST", "phone_role": "A", "placement": "desk"}, "events": None, "sheet": None}
    (b / "metadata.json").write_text(json.dumps(md))
    return b


class CheckBreathingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_edr_and_acc_recover_a_slow_and_a_fast_rate(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0), ("stage_3_start", 150, 36.0)])
        r = breathing_by_step(b)
        rest, top = r["rest"], r["stage_3"]
        self.assertAlmostEqual(rest["edr_brpm"], 12.0, delta=2.0)
        self.assertAlmostEqual(rest["acc_brpm"], 12.0, delta=2.0)
        self.assertAlmostEqual(top["edr_brpm"], 36.0, delta=3.0)
        self.assertAlmostEqual(top["acc_brpm"], 36.0, delta=3.0)

    def test_heart_rate_is_timed_by_polar_timestamps_not_packet_arrival(self):
        # P03, 2026-10-14: timed by arrival, every step read 111 bpm (the 0.54 s packet period)
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0), ("stage_3_start", 150, 30.0)], hr_bpm=150.0)
        r = breathing_by_step(b)
        self.assertAlmostEqual(r["stage_3"]["hr_bpm"], 150.0, delta=5.0)
        self.assertAlmostEqual(r["stage_3"]["edr_brpm"], 30.0, delta=3.0)

    def test_heart_rate_at_rest_is_not_inflated_by_noise_peaks(self):
        # 2026-10-25: the 40 %-of-95th-percentile bar sat at the noise level; a 70 bpm rest read 153 bpm and RSA 26 br/min
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0, 70.0), ("stage_3_start", 150, 30.0, 140.0)])
        r = breathing_by_step(b)
        self.assertAlmostEqual(r["rest"]["hr_bpm"], 70.0, delta=3.0)
        self.assertAlmostEqual(r["rest"]["rsa_brpm"], 12.0, delta=2.0)
        self.assertAlmostEqual(r["stage_3"]["hr_bpm"], 140.0, delta=5.0)

    def test_steps_shorter_than_the_window_are_skipped(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0), ("sync_start", 20, 12.0), ("stage_1_start", 150, 20.0)])
        r = breathing_by_step(b)
        self.assertNotIn("sync", r)
        self.assertIn("stage_1", r)

    def test_manual_counts_decide_the_belt(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0), ("stage_3_start", 150, 36.0)])
        self.assertEqual(main([str(b), "--manual", "rest=12", "--manual", "stage_3=35"]), 0)     # within ±3 at the top stage
        self.assertEqual(main([str(b), "--manual", "rest=12", "--manual", "stage_3=28"]), 1)     # 8 off: both traces miss → belt
        self.assertEqual(main([str(b)]), 0)                                                       # no counts: report only

    def test_a_slow_line_while_exercising_is_flagged_locked_low(self):
        # P03, 2026-10-14: warm-up, stage 1 and the bout read 5–9 br/min on both H10 traces while the audio said 20–26
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0, 70.0), ("stage_1_start", 150, 6.0, 130.0)])
        r = breathing_by_step(b)
        self.assertEqual(r["stage_1"]["locked_low"], ["edr", "acc"])
        self.assertEqual(r["rest"]["locked_low"], [])

    def test_slow_breathing_at_rest_is_not_flagged(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 8.0, 70.0), ("stage_1_start", 150, 20.0, 110.0)])
        r = breathing_by_step(b)
        self.assertEqual(r["rest"]["locked_low"], []); self.assertEqual(r["stage_1"]["locked_low"], [])

    def test_a_real_fast_rate_while_exercising_is_not_flagged(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0, 70.0), ("stage_3_start", 150, 30.0, 140.0)])
        self.assertEqual(breathing_by_step(b)["stage_3"]["locked_low"], [])

    def test_a_slow_line_with_hr_near_rest_is_not_flagged(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0, 70.0), ("warm_up_start", 150, 8.0, 80.0)])
        self.assertEqual(breathing_by_step(b)["warm_up"]["locked_low"], [])          # 10 bpm above rest: not exercise yet

    def test_without_a_rest_step_the_lock_check_is_skipped(self):
        b = make_breathing_bundle(self.root, [("stage_1_start", 150, 6.0, 130.0)])
        self.assertIsNone(breathing_by_step(b)["stage_1"]["locked_low"])

    def test_a_locked_trace_cannot_pass_a_hand_count(self):
        b = make_breathing_bundle(self.root, [("rest_start", 150, 12.0, 70.0), ("stage_1_start", 150, 6.0, 130.0)])
        self.assertEqual(main([str(b), "--manual", "rest=12", "--manual", "stage_1=7"]), 1)

    def test_pure_functions_on_a_synthetic_series(self):
        hz = 100.0; f = 0.3
        series = [math.sin(2 * math.pi * f * i / hz) + 0.2 * math.sin(2 * math.pi * 1.5 * i / hz) for i in range(int(120 * hz))]
        self.assertAlmostEqual(acc_rate(series, hz), 18.0, delta=1.0)
        beats = [(i * 0.85, 800 * (1 + 0.15 * math.sin(2 * math.pi * f * i * 0.85))) for i in range(140)]
        self.assertAlmostEqual(edr_rate(beats), 18.0, delta=1.5)


if __name__ == "__main__":
    unittest.main()
