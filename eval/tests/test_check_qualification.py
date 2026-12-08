import csv, json, math, random, struct, tempfile, unittest, wave
from pathlib import Path
from eval.make_reference import render, TIMELINE
from eval.check_qualification import qualify, main
from eval.tests.test_check_capture import GOOD_READBACKS

RATE = 8000; H0 = 5_000_000_000_000; REF_AT_S = 7.0

def make_bundle(root, transform=None, dither=True, name="TEST_2026-09-24_150000", tap_late_s=0.0, hum_dbfs=None, hum_hz=1000, blip_before_s=None):
    b = root / name; b.mkdir(parents=True)
    ref = render(rate=RATE, seed=1)
    if transform: ref = transform(ref)
    rng = random.Random(7)
    pre = [0] * int(REF_AT_S * RATE); post = [0] * RATE
    x = [int(v * 0.3) for v in ref]
    samples = pre + x + post
    if blip_before_s is not None:   # a 60 ms 1 kHz blip before playback (11:43: afplay restarted, or a click)
        at = int((REF_AT_S - blip_before_s) * RATE); amp = 0.3 * 10 ** (-20 / 20) * 32768 * math.sqrt(2)
        for i in range(int(0.06 * RATE)): samples[at + i] += int(amp * math.sin(2 * math.pi * 1000 * i / RATE))
    if hum_dbfs is not None:   # a steady 1 kHz room hum that raises the floor the tones must clear
        a = 10 ** (hum_dbfs / 20) * 32768 * math.sqrt(2)
        samples = [int(v + a * math.sin(2 * math.pi * hum_hz * i / RATE + 0.7)) for i, v in enumerate(samples)]
    if dither: samples = [v + rng.choice((-1, 0, 1)) for v in samples]
    with wave.open(str(b / "audio_A.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(struct.pack("<%dh" % len(samples), *samples))
    with (b / "events.csv").open("w", newline="") as f:
        w = csv.writer(f); w.writerow(["host_time_ns", "label", "note"])
        w.writerow([H0, "recording_start", ""]); w.writerow([H0 + int((REF_AT_S + tap_late_s) * 1e9), "ref_start", ""]); w.writerow([H0 + int(70e9), "session_end", ""])
    md = {"schema_version": 3, "bundle_id_local": name, "readbacks": dict(GOOD_READBACKS), "faults": [],
          "audio_anchor": {"host_time_ns": H0, "sample_time": 99, "sample_rate": float(RATE), "system_uptime_s": 1.0},
          "audio": {"file": "audio_A.wav", "frames_written": len(samples), "duration_s": len(samples) / RATE, "buffers": 1, "dropouts": 0, "clipped_samples": 0},
          "imu": None, "strap": None, "session": None, "events": None, "sheet": None, "ended_by": "user", "error": None}
    (b / "metadata.json").write_text(json.dumps(md))
    ref_json = b / "reference.json"; ref_json.write_text(json.dumps({"tone_hz": 1000.0, "rate": RATE, "segments": TIMELINE}))
    return b, ref_json

def boost_tone_3(pcm):
    seg = next(s for s in TIMELINE if s["label"] == "tone_3")
    a, b = int(seg["start_s"] * RATE), int(seg["end_s"] * RATE)
    return pcm[:a] + [int(v * 2.0) for v in pcm[a:b]] + pcm[b:]

def wobble_tones(pcm, depth_db=3.0, hz=0.3):
    """A worn mic on a moving rider: the tone level sways ±depth_db at `hz` within every tone."""
    out = list(pcm)
    for seg in TIMELINE:
        if seg["kind"] == "tone":
            a, b = int(seg["start_s"] * RATE), int(seg["end_s"] * RATE)
            for i in range(a, b):
                out[i] = int(out[i] * 10 ** (depth_db * math.sin(2 * math.pi * hz * i / RATE) / 20))
    return out

def tone_instead_of_pink(pcm):
    out = list(pcm)
    for seg in TIMELINE:
        if seg["kind"] == "pink":
            a, b = int(seg["start_s"] * RATE), int(seg["end_s"] * RATE)
            for i in range(a, b): out[i] = int(1000 * math.sin(2 * math.pi * 500 * i / RATE))
    return out

class CheckQualificationTests(unittest.TestCase):
    def setUp(self): self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)
    def tearDown(self): self.tmp.cleanup()

    def test_clean_reference_passes(self):
        b, ref = make_bundle(self.root)
        r = qualify(b, ref)
        self.assertTrue(r["test3"]["pass"], r["test3"]); self.assertTrue(r["test4"]["pass"], r["test4"]); self.assertTrue(r["pass"])
        self.assertAlmostEqual(r["test3"]["steps_db"][0], 10.0, delta=0.5); self.assertAlmostEqual(r["test3"]["steps_db"][1], 10.0, delta=0.5)
        self.assertEqual(main([str(b), "--reference", str(ref)]), 0)
        self.assertIn("qualification", json.loads((b / "qa.json").read_text()))

    def test_agc_like_level_change_fails_test3(self):
        b, ref = make_bundle(self.root, transform=boost_tone_3)
        r = qualify(b, ref); self.assertFalse(r["test3"]["pass"]); self.assertFalse(r["pass"])

    def test_unsteady_tone_level_is_inconclusive_not_a_fail(self):
        b, ref = make_bundle(self.root, transform=wobble_tones)
        r = qualify(b, ref)
        self.assertEqual(r["test3"]["status"], "inconclusive")
        self.assertIn("not steady", " ".join(r["test3"]["problems"]))
        self.assertTrue(all(sp > 2.0 for sp in r["test3"]["stability_db"]), r["test3"]["stability_db"])
        self.assertEqual(main([str(b), "--reference", str(ref)]), 2)

    def test_steady_but_compressed_tones_still_fail(self):
        b, ref = make_bundle(self.root, transform=boost_tone_3)
        r = qualify(b, ref)
        self.assertEqual(r["test3"]["status"], "fail")
        self.assertTrue(all(sp < 1.0 for sp in r["test3"]["stability_db"]), r["test3"]["stability_db"])

    def test_spectral_hole_fails_test4(self):
        b, ref = make_bundle(self.root, transform=tone_instead_of_pink)
        r = qualify(b, ref); self.assertFalse(r["test4"]["pass"]); self.assertIn("hole", " ".join(r["test4"]["problems"]))

    def test_late_tap_is_realigned_on_the_tone_onset(self):
        b, ref = make_bundle(self.root, tap_late_s=5.65)
        r = qualify(b, ref)
        self.assertTrue(r["pass"], (r["test3"], r["test4"]))
        self.assertAlmostEqual(r["alignment"]["tap_offset_s"], 5.65, delta=0.06)
        self.assertEqual(r["alignment"]["method"], "tone_1_onset")

    def test_a_short_blip_before_playback_is_not_the_onset(self):
        b, ref = make_bundle(self.root, tap_late_s=1.0, blip_before_s=4.5)
        r = qualify(b, ref)
        self.assertAlmostEqual(r["alignment"]["tap_offset_s"], 1.0, delta=0.06)
        self.assertTrue(r["pass"], (r["test3"], r["test4"]))

    def test_early_tap_is_realigned_too(self):
        b, ref = make_bundle(self.root, tap_late_s=-3.0)
        r = qualify(b, ref)
        self.assertTrue(r["pass"]); self.assertAlmostEqual(r["alignment"]["tap_offset_s"], -3.0, delta=0.06)

    def test_undone_ref_start_is_ignored(self):
        b, ref = make_bundle(self.root)
        # a mistaken early ref_start, undone, before the real one
        rows = (b / "events.csv").read_text().splitlines()
        rows.insert(2, f"{H0 + 100},ref_start,"); rows.insert(3, f"{H0 + 200},undo,ref_start")
        (b / "events.csv").write_text("\n".join(rows) + "\n")
        r = qualify(b, ref, align=False)
        self.assertTrue(r["pass"], r["test3"])

    def test_no_align_uses_the_tap_as_is(self):
        b, ref = make_bundle(self.root, tap_late_s=5.65)
        r = qualify(b, ref, align=False)
        self.assertFalse(r["pass"]); self.assertEqual(r["alignment"]["method"], "tap")

    def test_no_tone_found_is_reported(self):
        b, ref = make_bundle(self.root, transform=lambda pcm: [0] * len(pcm))
        r = qualify(b, ref)
        self.assertEqual(r["alignment"]["method"], "tap"); self.assertIn("no 1 kHz onset", r["alignment"]["note"])

    def test_nothing_played_is_no_reference_not_a_volume_problem(self):
        # P03, 2026-10-14: the reference was tapped but never played; the script said INCONCLUSIVE and "raise the Mac volume"
        b, ref = make_bundle(self.root, transform=lambda pcm: [0] * len(pcm))
        r = qualify(b, ref)
        self.assertEqual(r["test3"]["status"], "no_reference"); self.assertEqual(r["test4"]["status"], "no_reference")
        self.assertFalse(r["pass"])
        self.assertNotIn("volume", " ".join(r["test3"]["problems"]))
        self.assertIn("no reference", r["test3"]["problems"][0])

    def test_room_noise_without_a_tone_is_no_reference_not_a_fail(self):
        # E1014-2, 2026-10-14: no tone, room at −36 dBFS; the script judged the noise and said FAIL with a "spectral hole"
        rng = random.Random(11)
        b, ref = make_bundle(self.root, transform=lambda pcm: [int(rng.gauss(0, 520 / 0.3)) for _ in pcm])
        r = qualify(b, ref)
        self.assertEqual(r["test3"]["status"], "no_reference"); self.assertEqual(r["test4"]["status"], "no_reference")
        self.assertLess(r["reference_check"]["tonality_db"], 20.0)

    def test_no_reference_exits_3_and_is_written_to_qa(self):
        b, ref = make_bundle(self.root, transform=lambda pcm: [0] * len(pcm))
        self.assertEqual(main([str(b), "--reference", str(ref)]), 3)
        qa = json.loads((b / "qa.json").read_text())
        self.assertEqual(qa["qualification"]["test3"]["status"], "no_reference")

    def test_no_align_still_checks_that_a_tone_was_played(self):
        b, ref = make_bundle(self.root, transform=lambda pcm: [0] * len(pcm))
        self.assertEqual(qualify(b, ref, align=False)["test3"]["status"], "no_reference")

    def test_a_played_tone_clears_the_tonality_bar_by_far(self):
        b, ref = make_bundle(self.root)
        r = qualify(b, ref)
        self.assertTrue(r["reference_check"]["found"]); self.assertGreater(r["reference_check"]["tonality_db"], 40.0)

    def test_tone_too_close_to_the_floor_is_inconclusive_not_a_fail(self):
        b, ref = make_bundle(self.root, hum_dbfs=-58)          # tone 3 recorded ≈ −50.5 dBFS, only ~8 dB above the hum
        r = qualify(b, ref)
        self.assertEqual(r["test3"]["status"], "inconclusive")
        self.assertIn("too quiet to judge", " ".join(r["test3"]["problems"]))
        self.assertEqual(r["test4"]["status"], "inconclusive")          # the hum also sits in the pink gaps
        self.assertFalse(r["pass"])
        self.assertEqual(main([str(b), "--reference", str(ref)]), 2)

    def test_low_hum_does_not_spoil_test4_judged_in_band(self):
        # 11:27 run: a loud room hum (mostly below 200 Hz) put the broadband gaps near the bursts,
        # but in the 200–4000 Hz band the bursts stood 28 dB above them
        b, ref = make_bundle(self.root, hum_dbfs=-36, hum_hz=50)
        r = qualify(b, ref)
        self.assertEqual(r["test4"]["status"], "pass", r["test4"])
        self.assertTrue(all(m > 20 for m in r["test4"]["margin_db"]))

    def test_floor_is_the_larger_of_centre_and_neighbours(self):
        from eval.check_qualification import narrowband_floor
        rng = random.Random(3); sigma = 300.0
        x = [rng.gauss(0, sigma) for _ in range(8 * RATE)]
        f = narrowband_floor(x, RATE, 1000.0)
        expected = 10 * math.log10(2 * sigma ** 2 / len(x) / 32768 ** 2)
        self.assertAlmostEqual(f["neighbours_dbfs"], expected, delta=3.0)
        self.assertEqual(f["floor_dbfs"], max(f["centre_dbfs"], f["neighbours_dbfs"]))
        tone = [v + 3000 * math.sin(2 * math.pi * 1000 * i / RATE) for i, v in enumerate(x)]   # a real 1 kHz hum
        g = narrowband_floor(tone, RATE, 1000.0)
        self.assertEqual(g["floor_dbfs"], g["centre_dbfs"])
        self.assertGreater(g["centre_dbfs"], g["neighbours_dbfs"] + 30)

    def test_clean_reference_reports_the_margin(self):
        b, ref = make_bundle(self.root)
        r = qualify(b, ref)
        self.assertEqual(r["test3"]["status"], "pass")
        self.assertGreater(min(r["test3"]["margin_db"]), 20)

    def test_digital_silence_between_bursts_fails_test4(self):
        b, ref = make_bundle(self.root, dither=False)
        r = qualify(b, ref); self.assertFalse(r["test4"]["pass"]); self.assertIn("gating", " ".join(r["test4"]["problems"]))
