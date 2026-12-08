"""The 14 FR1201R inputs.

Port of the frozen master-store input builder (`run_study.load` rest-relative step, `pruned_study.ewma_ff/ewma/peaks/
ranks`, `frozen_model.features`); it must give the identical input matrix (`python -m model.fr1201r.parity_inputs`).

From the window table (`features.windows`, `labels.targets`) and its six audio measurements (`features.hand`):

| # | Input | Definition |
|---|---|---|
| 1 | bpm | breathing rate minus the session's median breathing rate over its seated-rest windows |
| 2-4 | modulation_rest, centroid_rest, high_band_rest | the measurement minus the session's seated-rest median |
| 5-8 | *_ewma45_ff | moving average of 1-4: rises with a 45 s time constant, falls with 11.25 s |
| 9-10 | bpm_drop, high_band_rest_drop | 15 s moving average minus its maximum over the last 300 s |
| 11 | since_peak | seconds since that 300 s maximum of the 4-8 kHz average |
| 12-13 | bpm_rank, high_band_rest_rank | percentile among the session's earlier values; empty until 6 exist |
| 14 | seconds_since_start | seconds since the warm-up before stage 1 began, clipped to 0-3600 |

Causal: every input uses only the current and earlier windows. The averages and peaks restart at each recorded
segment; ranks run over the whole session. Missing values stay NaN (the model's imputer fills them).
"""
import math
from bisect import bisect_left, insort

import numpy as np

NAMES = ['bpm', 'modulation_rest', 'centroid_rest', 'high_band_rest', 'bpm_ewma45_ff', 'modulation_rest_ewma45_ff',
         'centroid_rest_ewma45_ff', 'high_band_rest_ewma45_ff', 'bpm_drop', 'high_band_rest_drop', 'since_peak',
         'bpm_rank', 'high_band_rest_rank', 'seconds_since_start']
HAND = {'bpm': 0, 'level': 1, 'modulation': 2, 'centroid': 3, 'crest': 4, 'high_band': 5}
CAP_S = 3600.0
MIN_REST_WINDOWS = 5


def window_order(rows):
    """Time order within each recorded segment: (trial, segment, start)."""
    return sorted(range(len(rows)), key=lambda i: (rows[i]['trial'], rows[i]['segment'], rows[i]['start']))


def rest_relative(rows, hand):
    """(n, 4) core measurements: breathing rate, modulation, centroid, 4-8 kHz, each minus its session's seated-rest
    median. Refuses a session with fewer than 5 rest windows, or fewer than 5 with a breathing rate."""
    hand = np.asarray(hand, dtype=float)
    trial = np.array([r['trial'] for r in rows]); rest = np.array([bool(r['rest_window']) for r in rows])
    core = np.column_stack([hand[:, HAND['bpm']], hand[:, HAND['modulation']], hand[:, HAND['centroid']], hand[:, HAND['high_band']]])
    for t in sorted(set(trial)):
        m = (trial == t) & rest
        if m.sum() < MIN_REST_WINDOWS:
            raise ValueError(f'{t}: too few seated-rest windows ({m.sum()})')
        b = core[m, 0]; b = b[np.isfinite(b)]
        if len(b) < MIN_REST_WINDOWS:
            raise ValueError(f'{t}: fewer than {MIN_REST_WINDOWS} seated-rest windows with a breathing rate')
        ref = np.r_[np.median(b), np.nanmedian(core[m, 1:], axis=0)]
        core[trial == t] = core[trial == t] - ref
    return core


def ewma(rows, order, X, tau=15.0, fall_tau=None):
    """Causal exponential moving average per recorded segment; with fall_tau, a falling value uses that time constant.
    Missing values leave the state unchanged."""
    out = np.full_like(X, np.nan); prev = None; s = None
    for i in order:
        r, x = rows[i], X[i]; key = (r['trial'], r['segment'])
        if prev is None or prev[0] != key:
            s = x.copy()
        else:
            dt = r['end'] - prev[1]
            t = tau if fall_tau is None else np.where(x < s, fall_tau, tau)
            a = 1 - np.exp(-dt / t) if fall_tau is not None else 1 - math.exp(-dt / tau)
            s = np.where(np.isfinite(x), np.where(np.isnan(s), x, s + a * (x - s)), s)
        out[i] = s; prev = (key, r['end'])
    return out


def peak_drop(rows, order, E, lead, window_s=300.0):
    """Each column of E minus its maximum over the last window_s seconds, plus seconds since the maximum of column
    `lead`; per recorded segment."""
    out = np.full((len(rows), E.shape[1] + 1), np.nan); buf = []; prev = None
    for i in order:
        r = rows[i]; key = (r['trial'], r['segment'])
        if prev != key:
            buf = []
        buf.append((r['end'], E[i])); buf = [b for b in buf if r['end'] - b[0] <= window_s]
        V = np.array([b[1] for b in buf])
        for j in range(E.shape[1]):
            out[i, j] = E[i, j] - np.nanmax(V[:, j]) if np.isfinite(V[:, j]).any() else np.nan
        v = V[:, lead]
        out[i, -1] = r['end'] - buf[int(np.nanargmax(v))][0] if np.isfinite(v).any() else np.nan
        prev = key
    return out


def ranks(rows, X, min_prior=6):
    """Percentile of each value among the session's earlier finite values (in start-time order, across segments);
    NaN until min_prior earlier values exist."""
    out = np.full_like(X, np.nan); seen = {}
    for i in sorted(range(len(rows)), key=lambda i: (rows[i]['trial'], rows[i]['start'])):
        lists = seen.setdefault(rows[i]['trial'], [[] for _ in range(X.shape[1])])
        for j in range(X.shape[1]):
            v = X[i, j]
            if np.isfinite(v):
                out[i, j] = bisect_left(lists[j], v) / len(lists[j]) if len(lists[j]) >= min_prior else np.nan
                insort(lists[j], v)
    return out


def exercise_start(phases):
    """Start of the warm-up that precedes stage 1 (the last one, if the session restarted its warm-up)."""
    s1 = [a for a, b, p in phases if p == 'stage_1']
    if not s1:
        raise ValueError('session has no stage_1 phase mark')
    w = [a for a, b, p in phases if p == 'warmup' and a < s1[0]]
    if not w:
        raise ValueError('session has no warm-up before stage_1')
    return max(w)


def build_inputs(rows, hand, sessions):
    """(n, 14) FR1201R input matrix, columns in NAMES order. rows: window table; hand: (n, 6) audio measurements;
    sessions: [{'trial', 'phases'}] (from features.windows)."""
    order = window_order(rows)
    core = rest_relative(rows, hand)
    e45 = ewma(rows, order, core, tau=45.0, fall_tau=45.0 / 4)
    sel = [0, 3]
    e15 = ewma(rows, order, core[:, sel], tau=15.0)
    pk = peak_drop(rows, order, e15, lead=1)
    rk = ranks(rows, core[:, sel])
    ex0 = {s['trial']: exercise_start(s['phases']) for s in sessions}
    t = np.clip(np.array([r['end'] - ex0[r['trial']] for r in rows]), 0, CAP_S)
    X = np.c_[core, e45, pk, rk, t]
    assert X.shape[1] == len(NAMES)
    return X
