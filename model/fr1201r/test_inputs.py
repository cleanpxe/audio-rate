"""Synthetic checks for model.fr1201r.inputs (no recordings: generated windows and measurements)."""
import math
import unittest

import numpy as np

from model.fr1201r import inputs as I


def windows(n=40, trial='T1', segment_break=None, rest_n=8):
    rows = []
    for k in range(n):
        seg = 2 if segment_break is not None and k >= segment_break else 1
        a = 5.0 * k
        rows.append(dict(trial=trial, segment=seg, start=a, end=a + 10, rest_window=k < rest_n))
    return rows


class RestRelative(unittest.TestCase):
    def test_subtracts_rest_medians(self):
        rows = windows(); hand = np.zeros((40, 6)); hand[:, 0] = 20.0; hand[:8, 0] = 16.0; hand[:, 5] = -60.0; hand[:8, 5] = -70.0
        core = I.rest_relative(rows, hand)
        self.assertTrue(np.allclose(core[:8, 0], 0) and np.allclose(core[8:, 0], 4))
        self.assertTrue(np.allclose(core[8:, 3], 10))

    def test_refuses_short_rest(self):
        with self.assertRaises(ValueError):
            I.rest_relative(windows(rest_n=4), np.zeros((40, 6)))

    def test_refuses_rest_without_breathing_rate(self):
        hand = np.zeros((40, 6)); hand[:8, 0] = np.nan; hand[:2, 0] = 15.0
        with self.assertRaises(ValueError):
            I.rest_relative(windows(), hand)


class Running(unittest.TestCase):
    def test_fast_fall_average(self):
        rows = windows(); order = I.window_order(rows); X = np.zeros((40, 1)); X[10:20, 0] = 10.0
        e = I.ewma(rows, order, X, tau=45.0, fall_tau=45.0 / 4)
        self.assertAlmostEqual(e[10, 0], 10 * (1 - math.exp(-5 / 45)))               # rises with 45 s
        self.assertAlmostEqual(e[20, 0], e[19, 0] * math.exp(-5 / 11.25))             # falls with 11.25 s

    def test_restarts_at_segment(self):
        rows = windows(segment_break=20); order = I.window_order(rows); X = np.ones((40, 1)); X[20:, 0] = 5.0
        e = I.ewma(rows, order, X, tau=15.0)
        self.assertEqual(e[20, 0], 5.0)                                               # new segment starts from its own value

    def test_missing_value_keeps_state(self):
        rows = windows(); order = I.window_order(rows); X = np.ones((40, 1)); X[5, 0] = np.nan
        e = I.ewma(rows, order, X, tau=15.0)
        self.assertEqual(e[5, 0], e[4, 0])

    def test_peak_drop_and_since_peak(self):
        rows = windows(n=80); order = I.window_order(rows); E = np.zeros((80, 2)); E[10, 1] = 9.0
        out = I.peak_drop(rows, order, E, lead=1)
        self.assertEqual(out[20, 1], -9.0); self.assertEqual(out[20, 2], 50.0)       # 10 windows (50 s) after the peak
        self.assertEqual(out[75, 1], 0.0)                                             # the peak has left the 300 s window

    def test_ranks_need_six_prior(self):
        rows = windows(); X = np.arange(40, dtype=float)[:, None]
        r = I.ranks(rows, X)
        self.assertTrue(np.isnan(r[:6, 0]).all()); self.assertEqual(r[6, 0], 1.0); self.assertEqual(r[39, 0], 1.0)


class Assembly(unittest.TestCase):
    def test_build_inputs(self):
        rows = windows(); hand = np.random.default_rng(0).normal(size=(40, 6)); hand[:, 0] = 20.0
        sessions = [dict(trial='T1', phases=[(0, 40, 'rest'), (50, 100, 'warmup'), (100, 300, 'stage_1')])]
        X = I.build_inputs(rows, hand, sessions)
        self.assertEqual(X.shape, (40, len(I.NAMES)))
        self.assertEqual(X[0, -1], 0.0); self.assertEqual(X[39, -1], 205.0 - 50.0)    # seconds since warm-up start, clipped at 0

    def test_needs_stage_and_warmup(self):
        with self.assertRaises(ValueError):
            I.exercise_start([(0, 40, 'rest'), (50, 100, 'warmup')])


if __name__ == '__main__':
    unittest.main()
