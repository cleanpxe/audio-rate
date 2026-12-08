import csv
import json
import struct
import tempfile
import unittest
import wave
from pathlib import Path

from eval.check_clap import clap_offset, main
from eval.tests.test_check_capture import GOOD_READBACKS

RATE = 48000
ANCHOR_HOST_NS = 1_000_000_000_000  # 1000 s after boot
ANCHOR_SAMPLE_TIME = 8_146_221_572     # the engine's running sample position at the first buffer (real value from E0923-2)


def make_clap_bundle(root: Path, imu_offset_ms: float, name="TEST_2026-09-23_101010", imu_spike=True, stop_tap=False,
                     knock_mark_s=None, distractor_s=None, knock_amp=20000, bump=True, earlier_knock_marks=()):
    b = root / name
    b.mkdir(parents=True)
    n = 2 * RATE
    samples = [0] * n
    clap_sample = RATE  # exactly 1.000 s into the file
    samples[clap_sample] = knock_amp
    samples[clap_sample + 1] = -int(knock_amp * 0.6)
    samples[clap_sample + 2] = int(knock_amp * 0.3)
    if distractor_s is not None:                       # a louder, unrelated impulse (e.g. the electrode clap)
        samples[int(distractor_s * RATE)] = 32000
    if bump:
        samples[RATE // 2] = 3000  # a smaller earlier bump = runner-up
    with wave.open(str(b / "audio_A.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(struct.pack("<%dh" % n, *samples))
    clap_t_ns = ANCHOR_HOST_NS + int(1e9)  # anchor sample_time = 0
    imu_clap_ns = clap_t_ns + int(imu_offset_ms * 1e6)
    with (b / "imu_A.csv").open("w", newline="") as f:
        w = csv.writer(f); w.writerow(["t_ns", "sensor", "x", "y", "z"])
        t = ANCHOR_HOST_NS - int(0.5e9)
        step = 10_000_000
        hit = False
        spike_left = 0
        while t < ANCHOR_HOST_NS + int(2.5e9):
            mag = 1.0
            if not hit and t >= imu_clap_ns:
                hit = True; spike_left = 3
            if hit and spike_left > 0:
                mag = {3: 3.0, 2: 2.0, 1: 1.3}[spike_left] if imu_spike else 1.0 + 0.002 * spike_left; spike_left -= 1
            if stop_tap and ANCHOR_HOST_NS + int(2.2e9) <= t < ANCHOR_HOST_NS + int(2.23e9):
                mag = 5.0  # a Stop-button tap after the recording, larger than the real impulse
            w.writerow([t, "acc", "0.000000", "0.000000", f"{mag:.6f}"])
            w.writerow([t, "gyr", "0.000000", "0.000000", "0.000000"])
            t += step
    md = {"schema_version": 1, "app_version": "0.1.0", "created_at": "2026-09-23T15:10:10Z",
          "bundle_id_local": name, "readbacks": dict(GOOD_READBACKS), "faults": [],
          "audio_anchor": {"host_time_ns": ANCHOR_HOST_NS, "sample_time": ANCHOR_SAMPLE_TIME, "sample_rate": float(RATE), "system_uptime_s": 1000.1},
          "audio": {"file": "audio_A.wav", "frames_written": n, "duration_s": 2.0, "buffers": 20, "dropouts": 0, "clipped_samples": 0},
          "imu": None, "ended_by": "user", "error": None}
    (b / "metadata.json").write_text(json.dumps(md))
    if knock_mark_s is not None:
        with (b / "events.csv").open("w", newline="") as f:
            w = csv.writer(f); w.writerow(["host_time_ns", "label", "note"])
            for t in earlier_knock_marks:          # quiet attempts before the one that counted
                w.writerow([ANCHOR_HOST_NS + int(t * 1e9), "knock", ""])
            w.writerow([ANCHOR_HOST_NS + int(knock_mark_s * 1e9), "knock", ""])
    return b


class CheckClapTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_offset_is_measured_and_passes_within_tolerance(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0)
        r = clap_offset(b)
        self.assertEqual(r["audio_sample"], RATE)
        self.assertEqual(r["audio_t_ns"], ANCHOR_HOST_NS + 1_000_000_000)
        # IMU samples sit on a 10 ms grid that starts 0.5 s before the anchor, so the spike lands on
        # the first grid point >= clap + 3 ms, i.e. +10 ms
        self.assertEqual(r["offset_ms"], 10.0)
        self.assertEqual(r["audio_runner_up_sample"], RATE // 2)
        self.assertEqual(main([str(b)]), 0)

    def test_large_offset_fails(self):
        b = make_clap_bundle(self.root, imu_offset_ms=25.0)
        r = clap_offset(b)
        self.assertEqual(r["offset_ms"], 30.0)
        self.assertEqual(main([str(b)]), 1)

    def test_no_imu_impulse_fails_even_when_offset_is_small(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, imu_spike=False)
        r = clap_offset(b)
        self.assertFalse(r["imu_impulse_present"])
        self.assertEqual(main([str(b)]), 1)

    def test_later_stop_tap_does_not_steal_the_pick(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, stop_tap=True)
        r = clap_offset(b)
        self.assertEqual(r["offset_ms"], 10.0)
        self.assertGreater(r["imu_global_jerk_g"], r["imu_jerk_g"])   # the tap is the global max, not the pick
        self.assertEqual(main([str(b)]), 0)

    def test_knock_mark_picks_the_knock_over_a_louder_impulse(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, knock_mark_s=1.1, distractor_s=0.05)
        r = clap_offset(b)
        self.assertEqual(r["anchor"], "knock_event")
        self.assertEqual(r["audio_sample"], RATE)
        self.assertEqual(r["offset_ms"], 10.0)
        self.assertEqual(main([str(b)]), 0)

    def test_undone_knock_mark_is_ignored(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, knock_mark_s=1.1, distractor_s=0.05)
        with (b / "events.csv").open("a") as f:
            f.write(f"{ANCHOR_HOST_NS + int(1.5e9)},knock,\n{ANCHOR_HOST_NS + int(1.6e9)},undo,knock\n")
        r = clap_offset(b)
        self.assertEqual(r["anchor"], "knock_event"); self.assertEqual(r["audio_sample"], RATE)

    def test_the_last_knock_mark_is_the_one_that_counts(self):
        # 09-29 11:09: two soft knocks (inaudible), then a real one; the check must judge the retry
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, knock_mark_s=1.1, earlier_knock_marks=(0.05, 0.2), bump=False)
        r = clap_offset(b)
        self.assertEqual(r["anchor"], "knock_event")
        self.assertEqual(r["knock_mark_ns"], ANCHOR_HOST_NS + int(1.1e9))
        self.assertEqual(r["knock_marks"], 3)
        self.assertEqual(r["audio_sample"], RATE)
        self.assertTrue(r["audio_impulse_present"])
        self.assertEqual(main([str(b)]), 0)

    def test_without_the_mark_the_louder_impulse_wins(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, distractor_s=0.3)
        r = clap_offset(b)
        self.assertEqual(r["anchor"], "loudest_impulse")
        self.assertEqual(r["audio_sample"], int(0.3 * RATE))

    def test_inaudible_knock_fails(self):
        b = make_clap_bundle(self.root, imu_offset_ms=3.0, knock_mark_s=1.1, knock_amp=55, bump=False)
        r = clap_offset(b)
        self.assertFalse(r["audio_impulse_present"])
        self.assertEqual(main([str(b)]), 1)

    def _route(self, b, port_type):
        md = json.loads((b / "metadata.json").read_text()); md["readbacks"]["route_port_type"] = port_type
        (b / "metadata.json").write_text(json.dumps(md))

    def test_wired_or_usb_mic_has_no_knock_test(self):
        for port in ("MicrophoneWired", "USBAudio"):
            b = make_clap_bundle(self.root / port, imu_offset_ms=65.0, imu_spike=False)   # E1007-1: no IMU impulse, +40 ms
            self._route(b, port)
            self.assertEqual(main([str(b)]), 0)            # not applicable: the mic is not on the phone
            self.assertEqual(main([str(b), "--force-knock"]), 1)   # unless the knock is demanded

    def test_built_in_mic_keeps_the_knock_test(self):
        b = make_clap_bundle(self.root, imu_offset_ms=65.0)
        self._route(b, "MicrophoneBuiltIn")
        self.assertEqual(main([str(b)]), 1)

    def test_tolerance_flag(self):
        b = make_clap_bundle(self.root, imu_offset_ms=25.0)
        self.assertEqual(main([str(b), "--tol-ms", "40"]), 0)


if __name__ == "__main__":
    unittest.main()
