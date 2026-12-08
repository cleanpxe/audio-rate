import json, math, struct, tempfile, unittest, wave
from pathlib import Path
from eval.make_reference import TIMELINE, render, write

def rms_dbfs(x): return 20 * math.log10(math.sqrt(sum(v * v for v in x) / len(x)) / 32768)

class MakeReferenceTests(unittest.TestCase):
    def test_timeline_is_62_seconds_and_contiguous(self):
        self.assertAlmostEqual(TIMELINE[-1]["end_s"], 66.0)
        for a, b in zip(TIMELINE, TIMELINE[1:]):
            self.assertAlmostEqual(a["end_s"], b["start_s"])
        self.assertEqual([s["label"] for s in TIMELINE if s["kind"] == "tone"], ["tone_1", "tone_2", "tone_3"])
        self.assertEqual([s["level_dbfs"] for s in TIMELINE if s["kind"] == "tone"], [-20, -30, -40])
        self.assertEqual(len([s for s in TIMELINE if s["kind"] == "pink"]), 3)
        self.assertEqual(TIMELINE[-1]["label"], "room_tone"); self.assertAlmostEqual(TIMELINE[-1]["end_s"] - TIMELINE[-1]["start_s"], 10.0)

    def test_rendered_levels(self):
        pcm = render(rate=8000, seed=1)
        self.assertEqual(len(pcm), 66 * 8000)
        for seg in TIMELINE:
            a, b = int(seg["start_s"] * 8000), int(seg["end_s"] * 8000)
            chunk = pcm[a + 4000:b - 4000] if seg["kind"] != "silence" else pcm[a:b]
            if seg["kind"] == "tone":
                self.assertAlmostEqual(rms_dbfs(chunk), seg["level_dbfs"], delta=0.1, msg=seg["label"])
            elif seg["kind"] == "pink":
                self.assertAlmostEqual(rms_dbfs(chunk), -30, delta=1.0, msg=seg["label"])
            else:
                self.assertTrue(all(v == 0 for v in chunk), seg["label"])

    def test_write_produces_wav_and_json(self):
        with tempfile.TemporaryDirectory() as d:
            wav_path, json_path = write(Path(d), rate=8000)
            with wave.open(str(wav_path)) as w:
                self.assertEqual((w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()), (8000, 1, 2, 66 * 8000))
            self.assertEqual(json.loads(json_path.read_text())["segments"], TIMELINE)
