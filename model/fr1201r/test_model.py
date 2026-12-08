"""Synthetic checks for model.fr1201r.fit, .filter and .evaluate (no recordings: generated windows and values)."""
import math
import unittest

import numpy as np

from model.fr1201r import evaluate as E
from model.fr1201r import filter as Fl
from model.fr1201r import fit as Ft


def windows(n=20, trial='T1', subject='S1', segment_break=None, phase='stage_1', rest_n=0):
    rows = []
    for k in range(n):
        seg = 2 if segment_break is not None and k >= segment_break else 1
        a = 5.0 * k
        rows.append(dict(trial=trial, subject=subject, segment=seg, start=a, end=a + 10,
                         phase='rest' if k < rest_n else phase, phase_start=0.0 if k >= rest_n else None,
                         protocol=k >= rest_n, target=50.0, rest_window=k < rest_n))
    return rows


class CatchUp(unittest.TestCase):
    def test_closes_22_percent_per_window(self):
        rows = windows(); raw = np.r_[0.0, np.full(19, 10.0)]
        out = Fl.catch_up(rows, list(range(20)), raw)
        self.assertEqual(out[0], 0.0)
        self.assertAlmostEqual(out[1], 10 * (1 - math.exp(-5 / 20)))            # 22% of the gap
        self.assertAlmostEqual(1 - math.exp(-5 / 20), 0.2212, places=4)

    def test_symmetric_fall(self):
        rows = windows(); raw = np.r_[10.0, np.zeros(19)]
        out = Fl.catch_up(rows, list(range(20)), raw)
        self.assertAlmostEqual(out[1], 10 * math.exp(-5 / 20))

    def test_restarts_at_segment(self):
        rows = windows(segment_break=10); raw = np.r_[np.zeros(10), np.full(10, 30.0)]
        out = Fl.catch_up(rows, list(range(20)), raw)
        self.assertEqual(out[10], 30.0)                                          # new segment starts from its own value

    def test_order_independent_of_index_order(self):
        rows = windows(); raw = np.linspace(0, 19, 20); idx = list(range(20))[::-1]
        out = Fl.catch_up(rows, idx, raw[idx])
        ref = Fl.catch_up(rows, list(range(20)), raw)
        self.assertTrue(np.allclose(out, ref[idx]))

    def test_gate_rest_sets_only_rest_to_zero(self):
        rows = windows(rest_n=5); shown = np.full(20, 40.0)
        g = Fl.gate_rest(rows, list(range(20)), shown)
        self.assertTrue((g[:5] == 0).all() and (g[5:] == 40).all())
        self.assertTrue((shown == 40).all())                                     # input not modified


class Weights(unittest.TestCase):
    def test_each_person_counts_equally(self):
        rows = windows(n=30, subject='A') + windows(n=10, subject='B', trial='T2')
        w = Ft.weights(rows, list(range(40)))
        self.assertAlmostEqual(w[:30].sum(), w[30:].sum())
        self.assertAlmostEqual(w.sum(), 40.0)


class FitAndEvaluate(unittest.TestCase):
    def data(self):
        rng = np.random.default_rng(0); rows = []
        for p in range(3):
            rows += windows(n=40, subject=f'S{p}', trial=f'T{p}')
        X = rng.normal(size=(120, 14)); y = 40 + 10 * X[:, 0] + rng.normal(scale=1, size=120)
        for r, t in zip(rows, y):
            r['target'] = float(t)
        return rows, X, y

    def test_fit_is_deterministic(self):
        rows, X, y = self.data(); idx = list(range(120))
        a = Ft.fit(X, y, rows, idx).predict(X); b = Ft.fit(X, y, rows, idx).predict(X)
        self.assertTrue(np.array_equal(a, b))
        self.assertEqual(Ft.fit(X, y, rows, idx)[-1].n_iter_, 60)

    def test_metrics(self):
        rows = windows(n=4); idx = list(range(4)); pred = np.array([52.0, 48.0, 50.0, 56.0])
        m = E.metrics(rows, idx, pred)
        self.assertAlmostEqual(m['mae'], 2.5); self.assertAlmostEqual(m['bias'], 1.5)       # errors +2, -2, 0, +6; self.assertEqual(m['n'], 4)

    def test_metrics_skip_rest_and_unlabelled(self):
        rows = windows(n=6, rest_n=2); rows[5]['target'] = None
        m = E.metrics(rows, list(range(6)), np.full(6, 60.0))
        self.assertEqual(m['n'], 3)

    def test_held_out_never_trains_on_the_person(self):
        rows, X, y = self.data(); seen = {}
        orig = Ft.fit
        def spy(X_, y_, rows_, idx_):
            seen.setdefault('subjects', []).append({rows_[i]['subject'] for i in idx_}); return orig(X_, y_, rows_, idx_)
        Ft.fit = spy
        try:
            pred, per = E.held_out(rows, X)
        finally:
            Ft.fit = orig
        self.assertEqual(sorted(per), ['S0', 'S1', 'S2'])
        self.assertTrue(all(len(s) == 2 for s in seen['subjects']))
        self.assertEqual(pred.shape, (120,))


if __name__ == '__main__':
    unittest.main()
