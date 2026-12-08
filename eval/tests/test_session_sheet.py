import json, tempfile, unittest
from pathlib import Path
from eval.session_sheet import merge, refresh_integrity
from eval.check_capture import check_bundle
from eval.tests.test_check_capture import make_bundle

class SessionSheetTests(unittest.TestCase):
    def setUp(self): self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)
    def tearDown(self): self.tmp.cleanup()

    def bundle(self):
        events = [(0, "recording_start"), (900, "session_end")]
        return make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0}, events=events, session={}, integrity=True)

    def test_merge_adds_sheet_and_keeps_everything_else(self):
        b = self.bundle()
        before = json.loads((b / "metadata.json").read_text())
        ratings = self.root / "ratings.csv"; ratings.write_text("stage,overall,legs,breathing\n1,11,12,10\n")
        sheet = merge(b, {"age": 24, "tanaka_hrmax": 191.2, "stage_w": [80, 120], "stop_rule": None}, ratings)
        after = json.loads((b / "metadata.json").read_text())
        self.assertEqual(sheet["age"], 24); self.assertEqual(sheet["ratings_file"], "ratings.csv")
        self.assertTrue((b / "ratings.csv").exists())
        for k in before:
            if k != "sheet": self.assertEqual(before[k], after[k], k)
        self.assertEqual(after["sheet"], sheet)
        # integrity refreshed: the whole bundle still passes, including ratings.csv in the manifest
        results = check_bundle(b)
        self.assertEqual([r for r, ok, _ in results if not ok], [])
        self.assertIn("ratings.csv", (b / "checksums.sha256").read_text())
        self.assertIn("ratings.csv", [f["path"] for f in json.loads((b / "ready.json").read_text())["files"]])

    def test_identity_like_key_refused(self):
        b = self.bundle()
        with self.assertRaises(ValueError): merge(b, {"name": "x"})
        with self.assertRaises(ValueError): merge(b, {"participant_email": "x"})

    def test_unknown_key_refused(self):
        with self.assertRaises(ValueError): merge(self.bundle(), {"shoe_size": 42})

    def test_needs_schema_three(self):
        b = make_bundle(self.root, imu={"hz": 100.0, "start_ns": 0, "seconds": 1.0})
        with self.assertRaises(ValueError): merge(b, {"age": 30})
