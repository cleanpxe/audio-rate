"""Synthetic checks for features/windows.py (no recordings: a generated bundle with noise audio)."""
import csv
import hashlib
import json
import tempfile
import unittest
import wave
from pathlib import Path

import numpy as np

from features import windows as W

RATE = 16000


def _write_bundle(d, clip_at_s=None):
    """Two recorded segments of 60 s with a 5 s zero-filled gap; events with a tap-through, a repeat, an undo,
    a rating and a session end. Elapsed time origin = host time 0."""
    rng = np.random.default_rng(0)
    seg = [(0, 0.0, 60), (1, 65.0, 60)]                                   # (index, start_elapsed_s, seconds)
    total = int((65 + 60) * RATE)
    pcm = np.zeros(total, dtype='<i2')
    for _, s0, secs in seg:
        a = int(s0 * RATE); pcm[a:a + secs * RATE] = (rng.normal(0, 2000, secs * RATE)).astype('<i2')
    if clip_at_s is not None:
        a = int(clip_at_s * RATE); pcm[a:a + 10] = 32767
    with wave.open(str(d / 'audio_A.wav'), 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(pcm.tobytes())
    with open(d / 'audio_segments.csv', 'w', newline='') as f:
        wr = csv.writer(f); wr.writerow(['kind', 'source_session_index', 'start_frame', 'end_frame_exclusive', 'frame_count', 'start_elapsed_s', 'end_elapsed_s'])
        for i, s0, secs in seg:
            a = int(s0 * RATE); wr.writerow(['recorded', i, a, a + secs * RATE, secs * RATE, s0, s0 + secs])
        wr.writerow(['gap', '', 60 * RATE, 65 * RATE, 5 * RATE, 60.0, 65.0])
    ev = [(0, 'rest_start'), (30, 'warmup_start'), (35, 'stage_1_start'), (50, 'knock'), (51, 'undo'),
          (70, 'stage_1_start'), (90, 'stage_2_start'), (100, 'rpe_1'), (125, 'session_end')]
    with open(d / 'events.csv', 'w', newline='') as f:
        wr = csv.writer(f); wr.writerow(['host_time_ns', 'label', 'note'])
        for t, label in ev: wr.writerow([int(t * 1e9), label, ''])
    (d / 'metadata.json').write_text(json.dumps({'time_origin_host_ns': 0, 'session': {'participant_code': 'P99', 'placement': 'earpods'}}))
    files = [dict(path=p, sha256=hashlib.sha256((d / p).read_bytes()).hexdigest()) for p in ('audio_A.wav', 'events.csv', 'audio_segments.csv')]
    (d / 'ready.json').write_text(json.dumps({'files': files}))


class TestPhases(unittest.TestCase):
    def test_tap_through_repeat_and_end(self):
        ev = [(0, 'recording_start'), (0, 'rest_start'), (30, 'warmup_start'), (35, 'stage_1_start'),
              (70, 'stage_1_start'), (90, 'stage_2_start'), (125, 'session_end')]
        self.assertEqual(W.phases_for(ev), [(0, 35, 'rest'), (35, 90, 'stage_1'), (90, 125, 'stage_2')])

    def test_no_end_is_open(self):
        self.assertEqual(W.phases_for([(0, 'rest_start'), (60, 'warmup_start')])[-1][1], float('inf'))


class TestWindows(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.d = Path(self.tmp.name) / 'P99_2099-01-01_Combined'; self.d.mkdir()
        _write_bundle(self.d, clip_at_s=72.0)
        self.rows, self.hand, self.sess = W.build_windows(self.d)

    def tearDown(self):
        self.tmp.cleanup()

    def test_grid_stays_inside_segments(self):
        self.assertEqual(len(self.rows), 22)                                  # 11 windows per 60 s segment
        for r in self.rows:
            lo, hi = self.sess['segments'][r['segment']]
            self.assertTrue(lo <= r['start'] and r['end'] <= hi)
        self.assertEqual(self.hand.shape, (22, 6))

    def test_undo_removes_knock_mask_and_rating_masks(self):
        masked = {r['start'] for r in self.rows if r['masked']}
        self.assertFalse(any(40 <= a <= 50 for a in masked))                  # the undone knock at 50 s masks nothing
        expect = {r['start'] for r in self.rows if r['start'] < 115 and r['end'] > 95}
        self.assertEqual(masked, expect)                                      # rating at 100 s masks -5..+15 s

    def test_rest_and_protocol(self):
        self.assertEqual(self.sess['rest_interval'], [0.0, 35.0])
        self.assertEqual([r['start'] for r in self.rows if r['rest_window']], [0.0, 5.0, 10.0, 15.0, 20.0, 25.0])
        for r in self.rows:
            self.assertEqual(r['protocol'], r['phase'] in W.PROTOCOL and not r['masked'])

    def test_clipping(self):
        hit = [r for r in self.rows if r['clipped']]
        self.assertTrue(hit and all(r['start'] <= 72 < r['end'] for r in hit))
        self.assertTrue(all(r['rail_fraction'] > 0 for r in hit))

    def test_changed_file_is_refused(self):
        with open(self.d / 'events.csv', 'a') as f: f.write('999,note,\n')
        with self.assertRaises(ValueError): W.build_windows(self.d)

    def test_cli_refuses_output_inside_repo(self):
        repo = Path(W.__file__).resolve().parents[1]
        with self.assertRaises(SystemExit): W.main([str(self.d), '--out', str(repo / 'tmp_should_not_exist')])
        self.assertFalse((repo / 'tmp_should_not_exist').exists())


if __name__ == '__main__':
    unittest.main()
