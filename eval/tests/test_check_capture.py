import csv
import hashlib
import json
import struct
import tempfile
import unittest
import wave
from pathlib import Path

from eval.check_capture import check_bundle, main

GOOD_READBACKS = {
    "session_sample_rate": 16000.0, "input_node_sample_rate": 16000.0,
    "route_port_type": "MicrophoneBuiltIn", "route_port_name": "iPhone Microphone",
    "mode": "AVAudioSessionModeMeasurement", "category": "AVAudioSessionCategoryRecord",
    "voice_processing_enabled": False, "echo_cancelled_input_available": False,
    "echo_cancelled_input_enabled": False, "microphone_mode": "standard",
    "input_gain": 1.0, "input_gain_settable": False, "input_channels": 1,
    "io_buffer_duration_s": 0.256, "device_model": "iPhone17,1", "system_version": "26.6.2",
}


def write_imu(b: Path, hz=100.0, start_ns=0, seconds=1.0, sensors=("acc", "gyr"), non_monotonic=False, clock_delta_ms=12.0):
    with (b / "imu_A.csv").open("w", newline="") as f:
        w = csv.writer(f); w.writerow(["t_ns", "sensor", "x", "y", "z"])
        n = int(seconds * hz)
        for s in sensors:
            for i in range(n):
                t = start_ns + int(i * 1e9 / hz)
                if non_monotonic and i == 5:
                    t -= int(2e9 / hz)
                w.writerow([t, s, "0.000000", "0.000000", "1.000000" if s == "acc" else "0.000000"])


def write_strap(b: Path, seconds=5.0, rr_frac=1.0, ecg_hz=130.0, acc_hz=100.0, gap_s=0.0, drift_ms=0.0, ecg_spike_at_s=None,
                host0=170_000_000_000_000, polar0=840_000_000_000_000_000, acc_startup_jumps=0):
    """Synthetic H10 files. arrival = polar − polar0 + host0 (+ linear drift_ms across the recording)."""
    def arrival(polar_ts):
        frac = (polar_ts - polar0) / (seconds * 1e9)
        return int(polar_ts - polar0 + host0 + frac * drift_ms * 1e6)
    with (b / "h10_rr.csv").open("w", newline="") as f:
        w = csv.writer(f); w.writerow(["arrival_host_ns", "hr", "rr_ms", "contact"])
        n = int(seconds)
        for i in range(n):
            t = host0 + int(i * 1e9)
            w.writerow([t, 78, 780 if i < int(round(n * rr_frac)) else "", 1])
    for name, hz, cols in (("h10_ecg.csv", ecg_hz, ["uv"]), ("h10_acc.csv", acc_hz, ["x_mg", "y_mg", "z_mg"])):
        with (b / name).open("w", newline="") as f:
            w = csv.writer(f); w.writerow(["arrival_host_ns", "polar_ts_ns"] + cols)
            n = int(seconds * hz)
            if name == "h10_acc.csv":           # H10 start-up transient (E0929): leading samples 1.242 s apart, all arriving at once
                for j in range(acc_startup_jumps):
                    ts = polar0 - (acc_startup_jumps - j) * 1_242_000_000
                    w.writerow([host0, ts, 0, 0, 1000])
            for i in range(n):
                ts = polar0 + int(i * 1e9 / hz)
                if gap_s and name == "h10_ecg.csv" and i >= n // 2:
                    ts += int(gap_s * 1e9)
                val = 100
                if ecg_spike_at_s is not None and name == "h10_ecg.csv" and abs(i / hz - ecg_spike_at_s) < 1.5 / hz:
                    val = 5000
                w.writerow([arrival(ts), ts] + ([val] if len(cols) == 1 else [0, 0, 1000]))


def write_integrity(b: Path, audio_file="audio_A.wav"):
    """checksums.sha256 for every file, then ready.json (Ray's contract) — mirrors the app's SessionBundle.finalise."""
    names = sorted(p.name for p in b.iterdir() if p.is_file() and not p.name.startswith(".") and p.name not in ("ready.json", "checksums.sha256"))
    sha = lambda n: hashlib.sha256((b / n).read_bytes()).hexdigest()
    (b / "checksums.sha256").write_text("".join(f"{sha(n)}  {n}\n" for n in names))
    files = sorted(p.name for p in b.iterdir() if p.is_file() and not p.name.startswith(".") and p.name != "ready.json")
    (b / "ready.json").write_text(json.dumps({"schema_version": "audiorate-handoff-1", "complete": True, "session_id": b.name,
        "audio_file": audio_file, "completed_utc": "2026-09-24T20:00:00Z",
        "files": [{"path": n, "size_bytes": (b / n).stat().st_size, "sha256": sha(n)} for n in files]}, indent=2))


def make_bundle(root: Path, name="TEST_2026-09-23_141502", rate=16000, frames=16000,
                readbacks=None, faults=None, audio=True, frames_written=None, imu=None, schema=None, strap=None,
                events=None, session=None, integrity=False, role="A"):
    b = root / name
    b.mkdir(parents=True)
    audio_file = f"audio_{role}.wav"
    with wave.open(str(b / audio_file), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(struct.pack("<%dh" % frames, *([0] * frames)))
    md = {
        "schema_version": 0, "app_version": "0.1.0", "created_at": "2026-09-23T19:15:02Z",
        "bundle_id_local": name, "readbacks": readbacks or dict(GOOD_READBACKS),
        "faults": faults or [],
        "audio_anchor": {"host_time_ns": 1, "sample_time": 0, "sample_rate": 16000.0, "system_uptime_s": 1.0},
        "audio": {"file": audio_file, "frames_written": frames if frames_written is None else frames_written,
                  "duration_s": frames / rate, "buffers": 4, "dropouts": 0, "clipped_samples": 0} if audio else None,
        "ended_by": "user", "error": None,
    }
    if imu is not None:
        write_imu(b, **imu)
        hz = imu.get("hz", 100.0); n = int(imu.get("seconds", 1.0) * hz); s0 = imu.get("start_ns", 0)
        stats = {"count": n, "achieved_hz": hz, "dropouts": 0, "max_gap_ms": 10.0,
                 "first_t_ns": s0, "last_t_ns": s0 + int((n - 1) * 1e9 / hz)}
        md["imu"] = {"file": "imu_A.csv", "requested_hz": 100.0, "acc": stats, "gyr": stats,
                     "start_host_ns": s0, "clock_delta_ms": imu.get("clock_delta_ms", 12.0), "errors": 0}
        md["schema_version"] = 1
    else:
        md["imu"] = None
    if strap is not None:
        write_strap(b, **{k: v for k, v in strap.items() if k not in ("disconnects", "offered_empty")})
        sec = int(strap.get("seconds", 5))
        md["strap"] = {"device_id": "00000000", "name": "Polar H10 00000000", "battery_percent": 100,
                       "device_info": {"firmware_revision": "5.0.0"}, "local_time_set_unix_ns": 1, "local_time_readback_unix_ns": 2,
                       "ecg": {"offered": {} if strap.get("offered_empty") else {"sample_rate": [130], "resolution": [14]},
                               "chosen": {"sample_rate": 130, "resolution": 14}},
                       "acc": {"offered": {} if strap.get("offered_empty") else {"sample_rate": [25, 50, 100, 200], "range": [2, 4, 8], "resolution": [16]},
                               "chosen": {"sample_rate": int(strap.get("acc_hz", 100)), "range": 4, "resolution": 16}},
                       "rr": {"packets": sec, "packets_with_rr": sec, "rr_count": sec, "contact_true_packets": sec},
                       "ecg_stats": {"packets": 1, "samples": 1, "first_polar_ts_ns": 0, "last_polar_ts_ns": 1, "max_gap_ms": 7.7,
                                     "first_arrival_minus_polar_ms": 0, "ended_early": False, "last_error": None},
                       "acc_stats": {"packets": 1, "samples": 1, "first_polar_ts_ns": 0, "last_polar_ts_ns": 1, "max_gap_ms": 10.0,
                                     "first_arrival_minus_polar_ms": 0, "ended_early": False, "last_error": None},
                       "disconnects": strap.get("disconnects", 0), "files": ["h10_rr.csv", "h10_ecg.csv", "h10_acc.csv"]}
        md["schema_version"] = 2
    else:
        md["strap"] = None
    if events is not None:
        a0 = md["audio_anchor"]["host_time_ns"]
        with (b / "events.csv").open("w", newline="") as f:
            w = csv.writer(f); w.writerow(["host_time_ns", "label", "note"])
            for e in events:   # (offset_ms, label) or (offset_ms, label, note)
                w.writerow([a0 + int(e[0] * 1e6), e[1], e[2] if len(e) > 2 else ""])
        md["events"] = {"file": "events.csv", "count": len(events), "first_label": events[0][1] if events else None,
                        "last_label": events[-1][1] if events else None, "aborted": any(e[1] == "aborted" for e in events)}
        md["schema_version"] = 3
    else:
        md["events"] = None
    if session is not None:
        md["session"] = {"participant_code": session.get("code", name.split("_")[0]), "phone_role": session.get("role", role),
                         "placement": session.get("placement", "desk"), "distance_cm": None, "experimenter": "XX", "note": ""}
        md["schema_version"] = 3
    else:
        md["session"] = None
    md.setdefault("sheet", None)
    if schema is not None:
        md["schema_version"] = schema
    (b / "metadata.json").write_text(json.dumps(md))
    if integrity:
        write_integrity(b, audio_file)
    return b


class CheckCaptureTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def failed(self, results):
        return [name for name, ok, _ in results if not ok]

    def test_good_bundle_passes_everything(self):
        results = check_bundle(make_bundle(self.root))
        self.assertEqual(self.failed(results), [])
        self.assertEqual(main([str(self.root / "TEST_2026-09-23_141502")]), 0)

    def test_wrong_rate_in_wav_fails(self):
        results = check_bundle(make_bundle(self.root, rate=22050))
        self.assertIn("wav_rate", self.failed(results))

    def test_native_48k_bundle_passes(self):
        rb = dict(GOOD_READBACKS); rb["session_sample_rate"] = 48000.0; rb["input_node_sample_rate"] = 48000.0
        results = check_bundle(make_bundle(self.root, rate=48000, frames=48000, readbacks=rb))
        self.assertEqual(self.failed(results), [])

    def test_wav_rate_must_match_session_rate(self):
        rb = dict(GOOD_READBACKS); rb["session_sample_rate"] = 48000.0; rb["input_node_sample_rate"] = 48000.0
        results = check_bundle(make_bundle(self.root, rate=16000, readbacks=rb))
        self.assertIn("wav_rate_matches_session", self.failed(results))

    def test_session_and_input_node_must_agree(self):
        rb = dict(GOOD_READBACKS); rb["input_node_sample_rate"] = 48000.0
        self.assertIn("rule_sample_rate_mismatch", self.failed(check_bundle(make_bundle(self.root, readbacks=rb))))

    def test_faults_recorded_by_app_fail(self):
        b = make_bundle(self.root, faults=[{"code": "mode", "message": "session mode X"}])
        self.assertIn("faults_empty", self.failed(check_bundle(b)))

    def test_python_recheck_catches_bluetooth_even_if_app_missed_it(self):
        rb = dict(GOOD_READBACKS); rb["route_port_type"] = "BluetoothHFP"
        results = check_bundle(make_bundle(self.root, readbacks=rb))
        self.assertIn("rule_route_port_type", self.failed(results))

    def test_python_recheck_each_rule(self):
        cases = {
            "session_sample_rate": ("rule_session_sample_rate", 22050.0),
            "input_node_sample_rate": ("rule_input_node_sample_rate", 22050.0),
            "mode": ("rule_mode", "AVAudioSessionModeDefault"),
            "category": ("rule_category", "AVAudioSessionCategoryPlayAndRecord"),
            "voice_processing_enabled": ("rule_voice_processing", True),
            "echo_cancelled_input_enabled": ("rule_echo_cancelled_input", True),
            "microphone_mode": ("rule_microphone_mode", "voiceIsolation"),
        }
        for i, (field, (rule, bad)) in enumerate(cases.items()):
            rb = dict(GOOD_READBACKS); rb[field] = bad
            b = make_bundle(self.root, name=f"TEST_2026-09-23_14150{i}", readbacks=rb)
            self.assertIn(rule, self.failed(check_bundle(b)), field)

    def test_frames_mismatch_fails(self):
        b = make_bundle(self.root, frames=16000, frames_written=15000)
        self.assertIn("frames_match", self.failed(check_bundle(b)))

    def test_missing_audio_section_fails_gracefully(self):
        b = make_bundle(self.root, audio=False)
        self.assertIn("frames_match", self.failed(check_bundle(b)))

    def test_bad_folder_name_is_refused(self):
        b = make_bundle(self.root, name="josh_2026-09-23")
        results = check_bundle(b)
        self.assertEqual([r[0] for r in results], ["folder_name"])
        self.assertFalse(results[0][1])

    def test_missing_wav_fails(self):
        b = make_bundle(self.root)
        (b / "audio_A.wav").unlink()
        self.assertIn("wav_exists", self.failed(check_bundle(b)))

    def test_schema_one_with_imu_passes(self):
        results = check_bundle(make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}))
        self.assertEqual(self.failed(results), [])

    def test_schema_one_without_imu_fails(self):
        b = make_bundle(self.root, schema=1)
        self.assertIn("imu_missing", self.failed(check_bundle(b)))

    def test_imu_rate_too_low_fails(self):
        b = make_bundle(self.root, imu={"hz": 60.0, "start_ns": 0, "seconds": 1.0})
        self.assertIn("imu_rate_acc", self.failed(check_bundle(b)))

    def test_imu_non_monotonic_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0, "non_monotonic": True})
        self.assertIn("imu_monotonic", self.failed(check_bundle(b)))

    def test_imu_missing_sensor_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0, "sensors": ("acc",)})
        self.assertIn("imu_both_sensors", self.failed(check_bundle(b)))

    def test_imu_outside_audio_span_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 10_000_000_000, "seconds": 1.0})
        self.assertIn("imu_within_audio", self.failed(check_bundle(b)))

    def test_imu_clock_delta_out_of_range_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0, "clock_delta_ms": 300.0})
        self.assertIn("imu_clock_delta", self.failed(check_bundle(b)))

    def test_schema_two_with_strap_passes(self):
        results = check_bundle(make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 5}))
        self.assertEqual(self.failed(results), [])
        self.assertIn("strap_ecg_rate", [r[0] for r in results])

    def test_schema_two_without_strap_is_informational(self):
        results = check_bundle(make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, schema=2))
        self.assertEqual(self.failed(results), [])
        self.assertIn("strap_absent", [r[0] for r in results])

    def test_strap_ecg_rate_wrong_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 5, "ecg_hz": 100.0})
        self.assertIn("strap_ecg_rate", self.failed(check_bundle(b)))

    def test_strap_disconnect_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 5, "disconnects": 1})
        self.assertIn("strap_disconnects", self.failed(check_bundle(b)))

    def test_strap_settings_must_be_logged(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 5, "offered_empty": True})
        self.assertIn("strap_settings_logged", self.failed(check_bundle(b)))

    def test_strap_acc_startup_transient_is_trimmed_for_the_rate(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 30, "acc_startup_jumps": 8})
        results = {r: (ok, d) for r, ok, d in check_bundle(b)}
        self.assertTrue(results["strap_acc_rate"][0], results["strap_acc_rate"])
        self.assertIn("start-up", results["strap_acc_rate"][1])

    def test_strap_missing_file_fails(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 5})
        (b / "h10_acc.csv").unlink()
        self.assertIn("strap_files_exist", self.failed(check_bundle(b)))

    # ---- schema 3 ----
    def full3(self, name="TEST_2026-09-23_141502", **kw):
        events = [(0, "recording_start"), (10, "rest_start"), (200, "ref_start"), (900, "session_end")]
        return make_bundle(self.root, name=name, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, strap={"seconds": 5},
                           events=kw.pop("events", events), session=kw.pop("session", {}), integrity=kw.pop("integrity", True), **kw)

    def test_schema_three_full_bundle_passes(self):
        results = check_bundle(self.full3())
        self.assertEqual(self.failed(results), [])
        for r in ("events_labels_known", "session_section", "checksums_match", "ready_json_valid"):
            self.assertIn(r, [x[0] for x in results])

    def test_role_b_bundle_passes(self):
        results = check_bundle(self.full3(role="B", session={"role": "B"}))
        self.assertEqual(self.failed(results), [])

    def test_settable_gain_off_the_study_value_fails(self):
        rb = dict(GOOD_READBACKS, route_port_type="MicrophoneWired", input_gain=0.6, input_gain_settable=True)
        self.assertIn("rule_input_gain_pinned", self.failed(check_bundle(self.full3(readbacks=rb))))

    def test_settable_gain_at_the_study_value_passes(self):
        rb = dict(GOOD_READBACKS, route_port_type="MicrophoneWired", input_gain=0.75, input_gain_settable=True)
        self.assertEqual(self.failed(check_bundle(self.full3(readbacks=rb, session={"placement": "boom"}))), [])   # a wired route is a boom, not a desk

    def test_fixed_gain_is_not_judged(self):
        rb = dict(GOOD_READBACKS, input_gain=1.0, input_gain_settable=False)
        self.assertNotIn("rule_input_gain_pinned", self.failed(check_bundle(self.full3(readbacks=rb))))

    def test_placement_must_match_the_input_route(self):
        wired = dict(GOOD_READBACKS, route_port_type="MicrophoneWired", route_port_name="Razer Kraken Ultimate", input_gain=0.75, input_gain_settable=True)
        earpods = dict(wired, route_port_name="EarPods")
        # E1007-1: a Razer boom headset logged as "earpods"
        self.assertIn("placement_matches_route", self.failed(check_bundle(self.full3(readbacks=wired, session={"placement": "earpods"}))))
        self.assertNotIn("placement_matches_route", self.failed(check_bundle(self.full3(name="TEST_2026-10-07_100001", readbacks=wired, session={"placement": "boom"}))))
        self.assertNotIn("placement_matches_route", self.failed(check_bundle(self.full3(name="TEST_2026-10-07_100002", readbacks=earpods, session={"placement": "earpods"}))))
        # a built-in mic cannot be a boom or EarPods; a mount, pocket or desk cannot be a headset
        self.assertIn("placement_matches_route", self.failed(check_bundle(self.full3(name="TEST_2026-10-07_100003", session={"placement": "boom"}))))
        self.assertIn("placement_matches_route", self.failed(check_bundle(self.full3(name="TEST_2026-10-07_100004", readbacks=wired, session={"placement": "handlebar_mount"}))))
        self.assertNotIn("placement_matches_route", self.failed(check_bundle(self.full3(name="TEST_2026-10-07_100005", session={"placement": "handlebar_mount"}))))

    # ---- audio rails (P03, 2026-10-14: 432 755 samples at full scale, metadata clipped_samples 0) ----
    RAIL_EVENTS = [(0, "recording_start"), (1000, "rest_start"), (5000, "sync_start"), (6000, "knock"),
                   (8000, "stage_1_start"), (18000, "session_end")]

    def rails_bundle(self, rails_at_s=(), n_each=100, value=32767, metadata_clipped=0, name="TEST_2026-10-14_120000"):
        rate, seconds = 16000, 20
        b = self.full3(name=name, frames=rate * seconds, events=self.RAIL_EVENTS)
        samples = [0] * (rate * seconds)
        for at in rails_at_s:
            i = int(at * rate)
            for k in range(n_each): samples[i + 2 * k] = value if k % 2 == 0 else -value
        with wave.open(str(b / "audio_A.wav"), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
            w.writeframes(struct.pack("<%dh" % len(samples), *samples))
        md = json.loads((b / "metadata.json").read_text()); md["audio"]["clipped_samples"] = metadata_clipped
        (b / "metadata.json").write_text(json.dumps(md))
        return b

    def test_rails_inside_a_step_fail_and_name_the_step(self):
        b = self.rails_bundle(rails_at_s=[12.0])                          # 100 of 160 000 stage-1 samples = 0.06 %
        res = {r: (ok, d) for r, ok, d in check_bundle(b)}
        self.assertFalse(res["audio_rails"][0]); self.assertIn("stage_1", res["audio_rails"][1])

    def test_pinned_at_32766_counts_as_the_rail(self):
        b = self.rails_bundle(rails_at_s=[12.0], value=32766)              # the EarPods' positive rail
        self.assertIn("audio_rails", self.failed(check_bundle(b)))

    def test_rails_from_a_deliberate_knock_are_excused(self):
        b = self.rails_bundle(rails_at_s=[6.5], metadata_clipped=100)      # within ±2 s of the knock mark
        self.assertNotIn("audio_rails", self.failed(check_bundle(b)))

    def test_a_handful_of_rail_samples_is_under_the_bar(self):
        b = self.rails_bundle(rails_at_s=[12.0], n_each=10, metadata_clipped=10)   # 0.006 % of the step
        self.assertNotIn("audio_rails", self.failed(check_bundle(b)))

    def test_metadata_must_agree_with_the_wav(self):
        b = self.rails_bundle(rails_at_s=[12.0], metadata_clipped=0)       # an app build before 2026-10-14
        self.assertIn("audio_rails_match_metadata", self.failed(check_bundle(b)))
        b2 = self.rails_bundle(rails_at_s=[12.0], metadata_clipped=100, name="TEST_2026-10-14_120001")
        self.assertNotIn("audio_rails_match_metadata", self.failed(check_bundle(b2)))

    # ---- per-mic pinned gain (2026-10-14, option 2) ----
    def test_python_gain_table_mirrors_the_swift_one(self):
        import re
        from eval.check_capture import MIC_GAINS, DEFAULT_GAIN
        swift = (Path(__file__).resolve().parents[2] / "capture/AudioRateCore/Sources/AudioRateCore/MicGain.swift").read_text()
        block = swift.split("public static let table: [Entry] = [", 1)[1].split("\n    ]", 1)[0]   # the literal only, not the comment's example
        rows = [(m, float(g)) for m, g in re.findall(r'\.init\(match: "([^"]+)", gain: ([0-9.]+)\)', block)]
        default = float(re.search(r"defaultGain: Double = ([0-9.]+)", swift).group(1))
        self.assertEqual(rows, MIC_GAINS); self.assertEqual(default, DEFAULT_GAIN)

    def test_each_mic_is_judged_against_its_own_pinned_gain(self):
        from unittest import mock
        earpods = lambda g: dict(GOOD_READBACKS, route_port_type="USBAudio", route_port_name="EarPods Microphone", input_gain=g, input_gain_settable=True)
        with mock.patch("eval.check_capture.MIC_GAINS", [("EarPods", 0.4), ("Razer Kraken", 0.75)]):
            self.assertNotIn("rule_input_gain_pinned", self.failed(check_bundle(self.full3(name="TEST_2026-10-14_130000", readbacks=earpods(0.4), session={"placement": "earpods"}))))
            self.assertIn("rule_input_gain_pinned", self.failed(check_bundle(self.full3(name="TEST_2026-10-14_130001", readbacks=earpods(0.75), session={"placement": "earpods"}))))

    def test_a_recorded_target_that_differs_from_the_table_fails(self):
        rb = dict(GOOD_READBACKS, route_port_type="USBAudio", route_port_name="EarPods Microphone", input_gain=0.75, input_gain_settable=True, input_gain_target=0.5)
        # the gain matches this checker's table (0.75) but the app recorded a different target: app build and checker out of step
        self.assertIn("rule_input_gain_pinned", self.failed(check_bundle(self.full3(name="TEST_2026-10-14_130002", readbacks=rb, session={"placement": "earpods"}))))

    def test_mid_session_gain_change_is_flagged(self):
        events = [(0, "recording_start"), (10, "rest_start"), (300, "note", "input gain changed 0.750 → 0.600; re-pinned to 0.75 (now 0.750)"),
                  (900, "session_end")]
        self.assertIn("input_gain_stable", self.failed(check_bundle(self.full3(events=events))))

    def test_unknown_event_label_fails(self):
        b = self.full3(events=[(0, "recording_start"), (5, "Stage One"), (900, "session_end")])
        self.assertIn("events_labels_known", self.failed(check_bundle(b)))

    def test_missing_end_mark_fails(self):
        b = self.full3(events=[(0, "recording_start"), (5, "rest_start")])
        self.assertIn("events_has_end", self.failed(check_bundle(b)))

    def test_tampered_wav_fails_checksums_and_manifest(self):
        b = self.full3()
        with (b / "audio_A.wav").open("r+b") as f:
            f.seek(100); f.write(b"\x7f")
        failed = self.failed(check_bundle(b))
        self.assertIn("checksums_match", failed); self.assertIn("ready_json_valid", failed)

    def test_manifest_with_bad_hash_fails(self):
        b = self.full3()
        m = json.loads((b / "ready.json").read_text()); m["files"][0]["sha256"] = "0" * 64
        (b / "ready.json").write_text(json.dumps(m))
        self.assertIn("ready_json_valid", self.failed(check_bundle(b)))

    def test_undo_removes_the_last_effective_mark(self):
        from eval.check_capture import effective_events
        rows = [(1, "recording_start", ""), (2, "rest_start", ""), (3, "stage_1_start", ""), (4, "stage_2_start", ""),
                (5, "undo", "stage_2_start"), (6, "rpe_1", ""), (7, "rpe_1", ""), (8, "undo", "rpe_1"), (9, "session_end", "")]
        eff, problems = effective_events(rows)
        self.assertEqual([l for _, l, _ in eff], ["recording_start", "rest_start", "stage_1_start", "rpe_1", "session_end"])
        self.assertEqual(problems, [])

    def test_undo_note_mismatch_is_reported(self):
        from eval.check_capture import effective_events
        _, problems = effective_events([(1, "rest_start", ""), (2, "undo", "ref_start")])
        self.assertEqual(len(problems), 1)

    def test_bundle_with_undo_and_sync_passes(self):
        events = [(0, "recording_start"), (10, "rest_start"), (20, "ref_start"), (30, "sync_start"), (40, "knock"),
                  (50, "stage_1_start"), (60, "undo"), (900, "session_end")]
        b = self.full3(events=events)
        # the fixture writes empty notes; give the undo its label
        text = (b / "events.csv").read_text().replace(",undo,\n", ",undo,stage_1_start\n")
        (b / "events.csv").write_text(text)
        from eval.tests.test_check_capture import write_integrity
        write_integrity(b)
        results = {r: (ok, d) for r, ok, d in check_bundle(b)}
        self.assertEqual([r for r, (ok, _) in results.items() if not ok], [])
        self.assertIn("1 undone", results["events_parses"][1])

    def test_undone_end_mark_fails_has_end(self):
        b = self.full3(events=[(0, "recording_start"), (10, "session_end"), (20, "undo")])
        self.assertIn("events_has_end", self.failed(check_bundle(b)))

    def test_session_code_must_match_folder(self):
        b = self.full3(session={"code": "P07"})
        self.assertIn("session_section", self.failed(check_bundle(b)))

    def test_main_returns_1_on_failure(self):
        make_bundle(self.root, rate=22050)
        self.assertEqual(main([str(self.root / "TEST_2026-09-23_141502")]), 1)


if __name__ == "__main__":
    unittest.main()
