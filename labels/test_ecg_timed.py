"""Synthetic checks for labels.ecg_timed: no recordings, generated beats only."""

import unittest

import numpy as np

from labels import ecg_timed as et


def synthetic(seed=0, minutes=12, lost_packets=(300, 700), missed_peak_rate=0.08):
    """True beat times with a rising-then-falling HR and breathing-linked variability; ECG peaks with 3 ms jitter and
    missed peaks; RR values rounded to 1 ms in packets of 1-3 beats, delivered in order about 1.8 s (sd 0.25 s) after
    their last beat, as on the 2026-11 sessions; some packets lost."""
    rng = np.random.default_rng(seed)
    t, beats = 0.0, []
    while t < minutes * 60:
        hr = 70 + 80 * np.sin(np.pi * t / (minutes * 60)) + 4 * np.sin(2 * np.pi * t / 4)
        t += 60 / hr
        beats.append(t)
    beats = np.array(beats)
    rr = np.round(np.diff(beats) * 1000)
    jittered = beats[1:] + rng.normal(0, .003, len(beats) - 1)
    peaks = np.sort(jittered[rng.random(len(beats) - 1) > missed_peak_rate])
    # the strap notifies about once a second with the beats completed since the last notification
    packets, previous, ends = [], -np.inf, beats[1:]
    for second in range(int(np.ceil(ends[-1])) + 1):
        idx = np.flatnonzero((ends >= second) & (ends < second + 1))
        if len(idx) == 0:
            continue
        arrival = max(ends[idx[-1]] + rng.normal(1.8, .25), previous + .05)
        packets.append((arrival, list(rr[idx])))
        previous = arrival
    kept = [p for j, p in enumerate(packets) if j not in lost_packets]
    return beats, peaks, kept


class ChainAlignment(unittest.TestCase):
    def test_beats_land_on_their_true_times(self):
        beats, peaks, packets = synthetic()
        runs = et.runs_from_packets(packets)
        self.assertGreaterEqual(len(runs), 2, 'lost packets should split the chain')
        errors, timed, total = [], 0, 0
        for run in runs:
            res = et.align_run(packets, run, peaks)
            n_beats = sum(len(packets[k][1]) for k in run)
            total += n_beats
            if res is None:            # a run too short to lock (< 20 beats) stays untimed by design
                self.assertLess(n_beats, 40)
                continue
            t, rr, qa = res
            ok = np.isfinite(t)
            timed += ok.sum()
            nearest = beats[np.clip(np.searchsorted(beats, t[ok]), 1, len(beats) - 1)]
            prev = beats[np.clip(np.searchsorted(beats, t[ok]) - 1, 0, len(beats) - 1)]
            errors += list(np.minimum(np.abs(nearest - t[ok]), np.abs(prev - t[ok])))
        self.assertGreater(timed / total, .95)
        self.assertLess(np.percentile(errors, 95), .01, 'beats should be placed within 10 ms of the true beat')

    def test_window_hr_matches_the_true_mean(self):
        beats, peaks, packets = synthetic(seed=1, lost_packets=())
        t_all, hr_all = [], []
        for run in et.runs_from_packets(packets):
            res = et.align_run(packets, run, peaks)
            if res is None:
                continue
            bt, bh = et.beat_hr(res[0], res[1])
            t_all.append(bt)
            hr_all.append(bh)
        t, hr = np.concatenate(t_all), np.concatenate(hr_all)
        true_t, true_hr = beats[1:], 60 / np.diff(beats)
        for start in (60.0, 300.0, 500.0):
            got = et.window_hr(t, hr, start)
            want = et.window_hr(true_t, true_hr, start)
            self.assertIsNotNone(got)
            self.assertAlmostEqual(got, want, delta=0.5)

    def test_window_hr_refuses_a_gap(self):
        t = np.array([1.0, 2.0, 3.0, 7.0, 8.0, 9.0, 10.0, 11.0])
        self.assertIsNone(et.window_hr(t, np.full(len(t), 60.0), 1.0))
        t = np.arange(0.0, 15.0, 1.0)
        self.assertAlmostEqual(et.window_hr(t, np.full(len(t), 60.0), 1.0), 60.0)

    def test_missed_beat_is_split(self):
        rr = np.array([500.0] * 6 + [1000.0] + [500.0] * 6)
        t = np.cumsum(rr) / 1000
        bt, bh = et.beat_hr(t, rr)
        self.assertEqual(len(bt), 14)
        self.assertTrue(np.allclose(bh, 120.0))


class EcgClock(unittest.TestCase):
    def test_latency_floor_recovers_offset_and_drift(self):
        rng = np.random.default_rng(2)
        polar = np.arange(0, 1800, 1 / 130)
        packet = np.repeat(np.arange(len(polar) // 73 + 1), 73)[:len(polar)]
        last = np.array([polar[packet == p].max() for p in range(packet.max() + 1)])
        true_offset, drift = 12.5, -20e-6
        latency = rng.gamma(2.0, 0.03, len(last))
        arrival = (last + true_offset + drift * last + latency)[packet]
        c0, c1, qa = et.ecg_clock(polar, arrival)
        self.assertAlmostEqual(c0, true_offset, delta=0.01)
        self.assertAlmostEqual(c1 * 1e6, drift * 1e6, delta=5)


if __name__ == '__main__':
    unittest.main()
