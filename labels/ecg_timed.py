"""ECG-timed beats from the H10 RR stream (vault: Decision - HR labels from the H10 RR stream, ECG as referee).

RR values arrive in Bluetooth packets stamped 1-3 s after their beats, one to three values per packet, so arrival
times cannot place beats. The ECG samples carry the strap's own clock. This module:

1. maps the ECG onto the host clock from the packet-latency floor (the fastest packets arrive with near-zero
   latency): host = polar + c0 + c1 * polar, fitted to per-60 s minima of (arrival - polar time of the last sample);
2. finds R-peaks on that clock (eval.check_breathing.r_peaks);
3. treats the RR values as one continuous beat chain (they are consecutive intervals at 1 ms resolution), split
   only where packets were lost or excluded, and tracks the chain onto the R-peaks block by block. A single
   1-3 beat packet fits several ECG positions inside its arrival window; a run of hundreds of beats does not;
4. splits missed beats (an RR 1.7-2.3x the local median) and drops other values > 20 % off the local median.

`window_hr` turns the beats into a time-weighted mean HR over a window (each beat's HR holds over its own interval).
Matching packet by packet (labels.alignment.match_packets) is kept for reference; on the 2026-11 sessions it left
13-32 % of values disputed.
"""

import argparse
import csv
import json
from itertools import groupby
from pathlib import Path

import numpy as np

from eval.check_breathing import r_peaks

ECG_HZ = 130
TOL_S = 0.015          # a chain beat counts as on an R-peak within 15 ms
BLOCK = 40             # beats per tracking block
TRACK_S = 0.06         # offset search around the previous block, seconds
MAX_GAP_S = 2.5        # longest beat gap a window may contain


# ---------------------------------------------------------------- ECG clock and peaks
def ecg_clock(polar_s, arrival_s):
    """polar_s: polar sample times (s, from the segment's first sample); arrival_s: host arrival per sample (packets
    share an arrival). Returns (c0, c1, qa) with host = polar + c0 + c1 * polar."""
    polar_s, arrival_s = np.asarray(polar_s, float), np.asarray(arrival_s, float)
    last = np.r_[np.flatnonzero(np.diff(arrival_s) != 0), len(arrival_s) - 1]     # last sample of each packet
    t, lat = polar_s[last], arrival_s[last] - polar_s[last]
    bins = np.floor(t / 60)
    pts = np.array([(t[bins == b].mean(), lat[bins == b].min()) for b in np.unique(bins)])
    if len(pts) >= 2:
        c1, c0 = np.polyfit(pts[:, 0], pts[:, 1], 1)
    else:
        c1, c0 = 0.0, float(pts[0, 1])
    resid = pts[:, 1] - (c0 + c1 * pts[:, 0])
    return float(c0), float(c1), dict(drift_ppm=float(c1 * 1e6), floor_resid_sd_ms=float(resid.std() * 1e3), packets=int(len(last)))


def ecg_peaks_host(polar_ns, uv, arrival_s):
    """R-peak times (host seconds, sorted, unique) and the clock QA."""
    polar_ns = np.asarray(polar_ns, dtype=np.int64)
    ps = (polar_ns - polar_ns[0]) / 1e9
    c0, c1, qa = ecg_clock(ps, arrival_s)
    peaks = np.unique([ps[i] + c0 + c1 * ps[i] for i, _ in r_peaks(list(uv), ECG_HZ)])
    qa['ecg_peaks'] = int(len(peaks))
    return peaks, qa


# ---------------------------------------------------------------- RR chain
def runs_from_packets(packets, excluded_after=(), gap_s=3.0, step_s=0.45):
    """packets: [(arrival_s, [rr_ms, ...])] in arrival order. Returns runs (lists of packet indexes) split at
    excluded packets, arrival gaps > gap_s, and lost packets (a lasting rise > step_s in the floor of
    arrival - chain time, compared over 10 packets before and after)."""
    n = len(packets)
    if n == 0:
        return []
    chain_end = np.cumsum([sum(iv) / 1000 for _, iv in packets])
    d = np.array([a for a, _ in packets]) - chain_end
    breaks = {k for k in range(1, n) if packets[k][0] - packets[k - 1][0] > gap_s or (k - 1) in excluded_after}
    rise = np.full(n, -np.inf)
    for k in range(10, n - 9):
        rise[k] = d[k:k + 10].min() - d[k - 10:k].min()
    k = 10
    while k < n - 9:
        if rise[k] > step_s:
            j = k + int(np.argmax(rise[k:k + 10]))
            breaks.add(j)
            k = j + 10
        else:
            k += 1
    edges = [0, *sorted(breaks), n]
    return [list(range(a, b)) for a, b in zip(edges, edges[1:]) if b > a]


def _nearest(peaks, x):
    j = np.clip(np.searchsorted(peaks, x), 1, len(peaks) - 1)
    return np.where(np.abs(peaks[j] - x) < np.abs(peaks[j - 1] - x), peaks[j], peaks[j - 1])


def _full_search(c, arrival, peaks, lag_lo=0.8, lag_hi=3.6):
    """Offset placing chain times c on the peaks, keeping the median arrival lag within [lag_lo, lag_hi]."""
    cands = set()
    for b in range(min(40, len(c))):
        lo, hi = np.searchsorted(peaks, [arrival[b] - lag_hi, arrival[b] - lag_lo])
        cands.update(round(p - c[b], 4) for p in peaks[lo:hi])
    best = None
    for o in cands:
        if not lag_lo <= np.median(arrival - (c + o)) <= lag_hi:
            continue
        hits = int((np.abs(_nearest(peaks, c + o) - (c + o)) < TOL_S).sum())
        if best is None or hits > best[0]:
            best = (hits, o)
    return None if best is None else best[1]


def align_run(packets, run, peaks):
    """Beat times (host s; NaN where a block could not be locked), RR (ms) and QA for one run."""
    rr = np.array([v for k in run for v in packets[k][1]], float)
    arrival = np.array([packets[k][0] for k in run for _ in packets[k][1]], float)
    c = np.cumsum(rr) / 1000
    n = len(c)
    if n < 20 or len(peaks) < 2:
        return None
    t = np.full(n, np.nan)
    previous, reacquired = None, 0
    for b0 in range(0, n, BLOCK):
        block = slice(b0, min(n, b0 + BLOCK))
        cb = c[block]
        offset = None
        if previous is not None:
            grid = previous + np.arange(-TRACK_S, TRACK_S + 1e-9, 0.002)
            hits = [(np.abs(_nearest(peaks, cb + g) - (cb + g)) < TOL_S).sum() for g in grid]
            if max(hits) >= .5 * len(cb):
                offset = grid[int(np.argmax(hits))]
        if offset is None:
            wide = slice(b0, min(n, b0 + 3 * BLOCK))
            offset = _full_search(c[wide], arrival[wide], peaks)
            reacquired += 1
            if offset is None:
                previous = None
                continue
        resid = _nearest(peaks, cb + offset) - (cb + offset)
        on_peak = np.abs(resid) < TOL_S
        if on_peak.sum() < .5 * len(cb):
            previous = None
            continue
        offset += np.median(resid[on_peak])
        t[block] = cb + offset
        previous = offset
    timed = np.isfinite(t)
    if timed.sum() < 20:
        return None
    hit = np.abs(_nearest(peaks, t[timed]) - t[timed]) < TOL_S
    lag = arrival[timed] - t[timed]
    qa = dict(beats=int(n), timed_beats=int(timed.sum()), hit_fraction=float(hit.mean()), reacquisitions=reacquired,
              lag_p1=float(np.percentile(lag, 1)), lag_p50=float(np.median(lag)), lag_p99=float(np.percentile(lag, 99)))
    return t, rr, qa


def beat_hr(t, rr):
    """Usable beats: (times, HR bpm). Missed beats (1.7-2.3x the 11-beat median) are split in two; other values more
    than 20 % off the median are dropped. Untimed beats (NaN) are skipped."""
    out_t, out_hr = [], []
    for i in range(len(rr)):
        if not np.isfinite(t[i]):
            continue
        med = np.median(rr[max(0, i - 5):i + 6])
        if 1.7 * med <= rr[i] <= 2.3 * med:
            out_t += [t[i] - rr[i] / 2000, t[i]]
            out_hr += [120000 / rr[i]] * 2
        elif abs(rr[i] - med) <= .2 * med:
            out_t.append(t[i])
            out_hr.append(60000 / rr[i])
    o = np.argsort(out_t)
    return np.asarray(out_t)[o], np.asarray(out_hr)[o]


def window_hr(t, hr, start, length=10.0):
    """Time-weighted mean HR over [start, start + length): each beat's HR holds over its own RR interval.
    None unless >= 90 % of the window is covered and no beat gap exceeds MAX_GAP_S."""
    end = start + length
    lo, hi = np.searchsorted(t, [start, end + 3])
    if hi - lo < 2:
        return None
    tt, hh = t[lo:hi], hr[lo:hi]
    overlap = np.clip(np.minimum(tt, end) - np.maximum(tt - 60 / hh, start), 0, None)
    if overlap.sum() < .9 * length or np.any(np.diff(np.r_[start, tt[tt <= end], end]) > MAX_GAP_S):
        return None
    return float((overlap * hh).sum() / overlap.sum())


# ---------------------------------------------------------------- bundles
def _segment(row):
    return int(row.get('source_session_index') or 1)


def bundle_beats(bundle):
    """{segment: (times, hr, qa)} for a session bundle (merged bundles carry source_session_index; single bundles
    are segment 1). Times are seconds on the bundle's elapsed host clock."""
    bundle = Path(bundle)
    with (bundle / 'h10_ecg.csv').open(newline='') as f:
        ecg = list(csv.DictReader(f))
    with (bundle / 'h10_rr.csv').open(newline='') as f:
        rr_rows = [r for r in csv.DictReader(f) if r['rr_ms']]
    out = {}
    for seg in sorted({_segment(r) for r in ecg}):
        e = [r for r in ecg if _segment(r) == seg]
        peaks, qa = ecg_peaks_host([int(r['polar_ts_ns']) for r in e], [float(r['uv']) for r in e], [float(r['elapsed_host_s']) for r in e])
        packets, excluded = [], set()
        for arrival, group in groupby((r for r in rr_rows if _segment(r) == seg), lambda r: r['elapsed_host_s']):
            group = list(group)
            values = [float(r['rr_ms']) for r in group]
            if any(r['contact'] != '1' for r in group) or not all(250 <= v <= 2000 for v in values):
                if packets:
                    excluded.add(len(packets) - 1)
                continue
            if packets and float(arrival) <= packets[-1][0]:
                packets[-1] = (packets[-1][0], packets[-1][1] + values)
            else:
                packets.append((float(arrival), values))
        times, hrs, runs = [], [], []
        for run in runs_from_packets(packets, excluded):
            res = align_run(packets, run, peaks)
            if res is None:
                runs.append(dict(beats=sum(len(packets[k][1]) for k in run), timed_beats=0))
                continue
            t, rr, rqa = res
            runs.append(rqa)
            bt, bh = beat_hr(t, rr)
            times.append(bt)
            hrs.append(bh)
        t = np.concatenate(times) if times else np.array([])
        hr = np.concatenate(hrs) if hrs else np.array([])
        o = np.argsort(t)
        n_rr = sum(len(v) for _, v in packets)
        timed = sum(r['timed_beats'] for r in runs)
        qa.update(rr_values=n_rr, runs=len(runs), timed_fraction=timed / max(1, n_rr),
                  hit_fraction=float(sum(r.get('hit_fraction', 0) * r['timed_beats'] for r in runs) / max(1, timed)), run_qa=runs)
        out[seg] = (t[o], hr[o], qa)
    return out


def main():
    ap = argparse.ArgumentParser(description='ECG-timed beats and QA for one session bundle.')
    ap.add_argument('bundle', type=Path)
    ap.add_argument('--out', type=Path, required=True, help='folder for beats_<segment>.csv and qa.json (outside the repo)')
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    qa = {}
    for seg, (t, hr, q) in bundle_beats(a.bundle).items():
        with (a.out / f'beats_{seg}.csv').open('w', newline='') as f:
            w = csv.writer(f)
            w.writerow(['t_host_s', 'hr_bpm'])
            w.writerows(zip(np.round(t, 4), np.round(hr, 3)))
        qa[seg] = q
        print(f"segment {seg}: {q['timed_fraction']:.0%} of {q['rr_values']} RR beats timed, {q['hit_fraction']:.0%} on an R-peak")
    (a.out / 'qa.json').write_text(json.dumps(qa, indent=1))


if __name__ == '__main__':
    main()
