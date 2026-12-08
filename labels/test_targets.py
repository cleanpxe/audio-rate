"""Synthetic checks for labels.targets (no recordings: generated RR rows and beats)."""
import unittest
from pathlib import Path

import numpy as np

from labels import targets as T


def rr_rows(hr_bpm=60.0, seconds=200, segment=1, contact='1', spike_every=None):
    rows, t = [], 0.0
    rr = 60000 / hr_bpm
    i = 0
    while t < seconds:
        v = rr * (3.0 if spike_every and i and i % spike_every == 0 else 1.0)
        t += v / 1000
        rows.append(dict(contact=contact, rr_ms=f'{v:.0f}', source_session_index=str(segment), elapsed_host_s=f'{t:.3f}'))
        i += 1
    return rows


class RestAndScale(unittest.TestCase):
    def test_tanaka_and_percent(self):
        self.assertAlmostEqual(T.hrmax_tanaka(21), 193.3)
        self.assertAlmostEqual(T.percent_hrr(135, 75, 195), 50.0)

    def test_rest_median_ignores_outliers(self):
        med, n = T.rest_hr(rr_rows(60, spike_every=10), (0, 180), 1)
        self.assertAlmostEqual(med, 60.0, places=6)          # 3x spikes fail the 20 % screen
        self.assertGreaterEqual(n, 60)

    def test_rest_refuses_too_few_beats(self):
        with self.assertRaises(ValueError):
            T.rest_hr(rr_rows(60, seconds=40), (0, 180), 1)   # about 40 beats

    def test_rest_ignores_no_contact_and_other_segments(self):
        rows = rr_rows(60, contact='0') + rr_rows(60, segment=2)
        with self.assertRaises(ValueError):
            T.rest_hr(rows, (0, 180), 1)


class Labels(unittest.TestCase):
    def test_label_rows(self):
        t = np.arange(0.5, 200, 0.5); hr = np.full(len(t), 120.0)     # 120 bpm, one beat every 0.5 s
        rows = [dict(segment=1, start=10.0), dict(segment=1, start=195.0), dict(segment=2, start=10.0)]
        out = T.label_rows(rows, {1: (t, hr, {})}, rest=60.0, hrmax=180.0)
        self.assertAlmostEqual(out[0]['hr'], 120.0); self.assertAlmostEqual(out[0]['target'], 50.0)
        self.assertIsNone(out[1]['target'])                            # window runs past the beats
        self.assertIsNone(out[2]['target'])                            # no beats in that segment



class CommandLine(unittest.TestCase):
    def test_out_folder_is_complete_for_evaluation(self):
        import json, tempfile
        with tempfile.TemporaryDirectory() as d:
            d = Path(d); win = d / 'win'; out = d / 'out'; win.mkdir()
            rows = [dict(trial='T1', segment=1, start=0.0)]
            (win / 'windows.json').write_text(json.dumps(rows))
            (win / 'sessions.json').write_text(json.dumps(dict(sessions=[dict(trial='T1', subject='P98', phases=[])])))
            np.savez_compressed(win / 'features.npz', hand=np.zeros((1, 6)))
            (d / 'inputs.json').write_text(json.dumps(dict(participants=dict(P98=dict(age=21)))))
            orig = T.label_session
            T.label_session = lambda b, r, s, age, ov: ([dict(x, hr=100.0, target=10.0) for x in r], dict(rest_bpm=60.0, rest_beats=70, rest_override=False, hrmax=193.3))
            try:
                T.main([str(win), '--merged', str(d), '--inputs', str(d / 'inputs.json'), '--out', str(out)])
            finally:
                T.label_session = orig
            self.assertEqual(json.loads((out / 'windows.json').read_text())[0]['target'], 10.0)
            self.assertEqual((out / 'sessions.json').read_text(), (win / 'sessions.json').read_text())
            self.assertTrue(np.array_equal(np.load(out / 'features.npz')['hand'], np.zeros((1, 6))))

if __name__ == '__main__':
    unittest.main()
