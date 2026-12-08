#!/usr/bin/env python3
"""check_strap.py — Phase 0 acceptance tests 6, 7, 8 on a session bundle with an H10.

Usage: python3 eval/check_strap.py <bundle_dir> [--rr-min 0.95] [--gap-max-s 1.0] [--drift-max-ppm 30]

6  RR coverage: packets carrying ≥ 1 RR interval / packets ≥ rr-min (at rest).
7  Continuity: largest Polar-timestamp gap in h10_ecg.csv and h10_acc.csv ≤ gap-max-s. A start-up
   transient (gaps whose samples arrive in the first 15 s) is excluded and reported, never hidden.
8  Clock: per stream, fit (arrival_host_ns − polar_ts_ns) against polar_ts_ns over packets;
   drift = slope × span, jitter = p95 |residual|; |slope| ≤ drift-max-ppm. The bar is a rate, not an
   absolute: the fitted line is what the plots and labels use, so a −23 ppm clock over 48 min (−66 ms,
   E1002-1 / E1007-1) is a known, corrected H10 behaviour, not a fault. Also, when the bundle
   has an audio anchor, the largest |ΔECG| within ±500 ms of the audio impulse is reported
   (the electrode clap). The impulse is searched ±1 s around the last `clap` mark, else in the 30 s
   after the last `sync_start` mark, else over the whole file (E1007-1: no clap mark, and the loudest
   transient of the session was 38 min in). QRS complexes are not claps: R peaks that keep the heart's rhythm
   (nearest neighbour within 30 % of the median RR, amplitude ≤ 1.5× the median R) are masked ±60 ms, and the
   largest step left must reach max(0.5× the typical R-wave step, 5× the median background step) — else "no
   electrode artifact" (P03, 10-14: an R wave, 573 µV at +272 ms, was reported as the clap). An ECG without a
   rhythm (synthetic flat lines) is searched as before. The ECG side is also searched on its own — the 30 s after
   the last `sync_start`, else ±1 s around the last `clap` mark — and its artifact's distance from the audio
   impulse is reported: more than 500 ms apart, they are not the same event (P03: ~1.75 s, the audio transient
   was probably the knock). Stdlib only; reads, never writes.
"""
import argparse
import csv
import json
import statistics
import sys
from pathlib import Path

try:
    from eval.check_capture import read_strap_stream, startup_trim, read_events_effective
    from eval.check_clap import find_audio_clap
    from eval.check_breathing import r_peaks
except ModuleNotFoundError:  # run as a script rather than as a module
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.check_capture import read_strap_stream, startup_trim, read_events_effective
    from eval.check_clap import find_audio_clap
    from eval.check_breathing import r_peaks

CLAP_WINDOW_S = 1.0          # ±1 s around a `clap` mark
SYNC_WINDOW_S = 30.0         # the 30 s after a `sync_start` mark: knock, then clap, in the runbook
QRS_HALF_MS = 60.0           # mask this far either side of an R peak
QRS_CONTEXT_S = 4.0          # look this far beyond the search window to see the rhythm
RHYTHM_TOL = 0.3             # a beat's nearest neighbour lies within ±30 % of the median RR
QRS_AMP_MAX = 1.5            # ...and its R amplitude is at most 1.5× the median R
QRS_STEP_MAX = 1.5           # a beat whose window holds a step > 1.5× the typical R step carries an artifact: unmasked
ONSET_LOOKBACK_MS = 100.0    # an artifact's time is its first edge: an earlier step this close and ≥ 80 % as large wins
ARTIFACT_R_FRAC = 0.5        # a clap step reaches half the typical R-wave step...
ARTIFACT_BG_X = 5.0          # ...and 5× the median step outside the QRS masks


def clap_search_window(bundle: Path, anchor):
    """(lo_sample, hi_sample, how): where to look for the electrode clap in the WAV."""
    rate = anchor["sample_rate"]
    def sample_of(host_ns): return int(round((host_ns - anchor["host_time_ns"]) / 1e9 * rate))
    if not (bundle / "events.csv").exists():
        return 0, None, "loudest_impulse"
    events = read_events_effective(bundle)
    claps = [t for t, l, _ in events if l == "clap"]
    if claps:
        c = sample_of(claps[-1]); half = int(CLAP_WINDOW_S * rate)
        return c - half, c + half, "clap_mark"
    syncs = [t for t, l, _ in events if l == "sync_start"]
    if syncs:
        c = sample_of(syncs[-1])
        return c, c + int(SYNC_WINDOW_S * rate), "sync_start_window"
    return 0, None, "loudest_impulse"


def rr_coverage(bundle: Path):
    packets, with_rr, rrs = {}, set(), []
    with (bundle / "h10_rr.csv").open(newline="") as f:
        for row in csv.DictReader(f):
            t = int(row["arrival_host_ns"]); packets[t] = True
            if row["rr_ms"]:
                with_rr.add(t); rrs.append(float(row["rr_ms"]))
    med = statistics.median(rrs) if rrs else 0.0
    outliers = sum(1 for r in rrs if med and abs(r - med) > 0.2 * med)
    return {"packets": len(packets), "with_rr": len(with_rr), "fraction": len(with_rr) / len(packets) if packets else 0.0,
            "rr_count": len(rrs), "median_ms": med, "outliers": outliers}


def continuity(bundle: Path, name: str, expected_hz: float):
    rows = read_strap_stream(bundle / name)
    k, trimmed_s = startup_trim(rows)
    rows = rows[k:]
    ts = [p for _, p, _ in rows]
    gaps = [(b - a) / 1e9 for a, b in zip(ts, ts[1:])]
    span = (ts[-1] - ts[0]) / 1e9 if len(ts) > 1 else 0.0
    return {"samples": len(ts), "max_gap_s": max(gaps) if gaps else 0.0,
            "achieved_hz": (len(ts) - 1) / span if span else 0.0, "duration_s": span, "expected_hz": expected_hz,
            "startup_trimmed": k, "startup_s": trimmed_s}


def drift(bundle: Path, name: str):
    rows = read_strap_stream(bundle / name)
    rows = rows[startup_trim(rows)[0]:]
    firsts = {}
    for arrival, polar, _ in rows:
        firsts.setdefault(arrival, polar)          # first sample of each packet
    pts = sorted((p, a) for a, p in firsts.items())
    if len(pts) < 3:
        return {"n_packets": len(pts), "drift_ms": 0.0, "jitter_p95_ms": 0.0, "slope_ppm": 0.0, "span_s": 0.0}
    x0 = pts[0][0]
    xs = [(p - x0) / 1e9 for p, _ in pts]                       # s since the first packet
    ys = [(a - p) / 1e6 for p, a in pts]                        # ms: arrival − polar
    n = len(xs); mx = sum(xs) / n; my = sum(ys) / n
    sxx = sum((x - mx) ** 2 for x in xs)
    b = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sxx if sxx else 0.0
    a = my - b * mx
    resid = sorted(abs(y - (a + b * x)) for x, y in zip(xs, ys))
    span = xs[-1] - xs[0]
    return {"n_packets": n, "slope_ppm": b * 1e3, "drift_ms": b * span, "jitter_p95_ms": resid[int(0.95 * (n - 1))],
            "span_s": span, "intercept_ms": a, "x0_polar_ns": x0}


def ecg_offset_vs_audio(bundle: Path, search_ms=500.0):
    md = json.loads((bundle / "metadata.json").read_text())
    anchor = md.get("audio_anchor")
    if not anchor or not (bundle / ((md.get("audio") or {}).get("file") or "audio_A.wav")).exists():
        return None
    lo, hi, how = clap_search_window(bundle, anchor)
    sample, _, rate, _ = find_audio_clap(bundle / ((md.get("audio") or {}).get("file") or "audio_A.wav"), lo=lo, hi=hi)
    audio_host = anchor["host_time_ns"] + int(round(sample / rate * 1e9))
    d = drift(bundle, "h10_ecg.csv")
    rows = read_strap_stream(bundle / "h10_ecg.csv")
    rows = rows[startup_trim(rows)[0]:]
    if not rows or "intercept_ms" not in d:
        return None

    def host_of(polar):   # arrival model: polar + a + b·x, x in s from the first packet
        x = (polar - d["x0_polar_ns"]) / 1e9
        return polar + (d["intercept_ms"] + d["slope_ppm"] / 1e3 * x) * 1e6

    ctx = [(host_of(p), v[0]) for _, p, v in rows if abs(host_of(p) - audio_host) <= (search_ms / 1e3 + QRS_CONTEXT_S) * 1e9]
    qrs = qrs_mask(ctx)
    best = largest_artifact(ctx, audio_host, search_ms, qrs)
    out = {"search": how, "audio_sample": sample, "qrs": {k: qrs[k] for k in ("rhythm", "beats_masked", "typical_r_step_uv", "bar_uv")},
           "ecg_side": ecg_side_search(bundle, rows, host_of, audio_host, search_ms)}
    if best is None:
        return {**out, "found": False, "reason": f"no ECG samples outside the QRS masks within ±{search_ms:g} ms of the audio impulse"}
    if best[0] < qrs["bar_uv"]:
        return {**out, "found": False, "reason": f"no electrode artifact: the largest step outside the QRS masks is {best[0]:.0f} µV, "
                                                 f"under the {qrs['bar_uv']:.0f} µV bar (typical R-wave step {qrs['typical_r_step_uv']:.0f} µV)"}
    return {**out, "found": True, "offset_ms": (best[1] - audio_host) / 1e6, "jerk_uv": best[0]}


def ecg_side_search(bundle: Path, rows, host_of, audio_host, search_ms):
    """The electrode clap looked for in the ECG on its own: the 30 s after the last `sync_start`, else ±1 s around
    the last `clap` mark; None without either mark. Reports the artifact's distance from the audio impulse."""
    if not (bundle / "events.csv").exists(): return None
    events = read_events_effective(bundle)
    syncs = [t for t, l, _ in events if l == "sync_start"]
    claps = [t for t, l, _ in events if l == "clap"]
    if syncs: lo, hi, how = syncs[-1], syncs[-1] + int(SYNC_WINDOW_S * 1e9), "sync_start_window"
    elif claps: lo, hi, how = claps[-1] - int(CLAP_WINDOW_S * 1e9), claps[-1] + int(CLAP_WINDOW_S * 1e9), "clap_mark"
    else: return None
    pad = QRS_CONTEXT_S * 1e9
    ctx = [(h, v[0]) for h, v in ((host_of(p), v) for _, p, v in rows) if lo - pad <= h <= hi + pad]
    qrs = qrs_mask(ctx)
    best = largest_artifact(ctx, (lo + hi) / 2, (hi - lo) / 2 / 1e6, qrs)
    if best is None or best[0] < qrs["bar_uv"]:
        return {"search": how, "found": False}
    off = (best[1] - audio_host) / 1e6
    return {"search": how, "found": True, "jerk_uv": best[0], "offset_from_audio_ms": off, "same_event": abs(off) <= search_ms}


def qrs_mask(ctx):
    """ctx = [(host_ns, uv)] in time order → R peaks that keep the heart's rhythm, the typical R-wave step and the
    artifact bar. No rhythm (fewer than 3 peaks, or a flat synthetic line) → nothing masked, bar 0."""
    none = {"rhythm": False, "beats_masked": 0, "typical_r_step_uv": None, "bar_uv": 0.0, "beat_ns": []}
    if len(ctx) < 10: return none
    hz = 1e9 / statistics.median(b[0] - a[0] for a, b in zip(ctx, ctx[1:]))
    peaks = [(ctx[i][0], amp) for i, amp in r_peaks([v for _, v in ctx], hz)]
    if len(peaks) < 3: return none
    rr = statistics.median(b[0] - a[0] for a, b in zip(peaks, peaks[1:]))
    amp = statistics.median(a for _, a in peaks)
    beats = []
    for k, (t, a) in enumerate(peaks):
        near = min(abs(t - peaks[j][0]) for j in (k - 1, k + 1) if 0 <= j < len(peaks))
        if abs(near - rr) <= RHYTHM_TOL * rr and a <= QRS_AMP_MAX * amp: beats.append(t)
    if len(beats) < 3: return none
    half = QRS_HALF_MS * 1e6
    step_of = {}
    for b in beats:
        steps = [abs(v2 - v1) for (t1, v1), (t2, v2) in zip(ctx, ctx[1:]) if abs(t1 - b) <= half and abs(t2 - b) <= half]
        if steps: step_of[b] = max(steps)
    typical = statistics.median(step_of.values()) if step_of else 0.0
    # a clap landing on a beat makes that beat's window an outlier: leave it unmasked so the clap can be found
    beats = [b for b in beats if step_of.get(b, 0.0) <= QRS_STEP_MAX * typical]
    in_qrs = lambda t: any(abs(t - b) <= half for b in beats)
    bg = [abs(v2 - v1) for (t1, v1), (t2, v2) in zip(ctx, ctx[1:]) if not in_qrs(t1) and not in_qrs(t2)]
    bar = max(ARTIFACT_R_FRAC * typical, ARTIFACT_BG_X * (statistics.median(bg) if bg else 0.0))
    return {"rhythm": True, "beats_masked": len(beats), "typical_r_step_uv": typical, "bar_uv": bar, "beat_ns": beats}


def largest_artifact(ctx, centre_ns, search_ms, qrs):
    """Largest |ΔECG| between consecutive samples within ±search_ms of centre_ns, both outside the QRS masks:
    (step_uv, host_ns) or None. The time is the artifact's first edge: a dip has two sharp edges, and an earlier
    step within ONSET_LOOKBACK_MS that is ≥ 80 % of the largest wins."""
    half = QRS_HALF_MS * 1e6
    in_qrs = lambda t: any(abs(t - b) <= half for b in qrs["beat_ns"])
    steps = [(abs(v2 - v1), t2) for (t1, v1), (t2, v2) in zip(ctx, ctx[1:])
             if abs(t2 - centre_ns) <= search_ms * 1e6 and not in_qrs(t1) and not in_qrs(t2)]
    if not steps: return None
    best = max(steps)
    first = min((t for j, t in steps if j >= 0.8 * best[0] and 0 <= best[1] - t <= ONSET_LOOKBACK_MS * 1e6), default=best[1])
    return best[0], first


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle")
    p.add_argument("--rr-min", type=float, default=0.95)
    p.add_argument("--gap-max-s", type=float, default=1.0)
    p.add_argument("--drift-max-ppm", type=float, default=30.0, help="clock-rate bar on the fitted slope; the drift in ms is reported, not judged")
    a = p.parse_args(argv)
    b = Path(a.bundle).expanduser().resolve()
    md = json.loads((b / "metadata.json").read_text())
    strap = md.get("strap") or {}
    ok = True

    rr = rr_coverage(b)
    t6 = rr["fraction"] >= a.rr_min
    ok = ok and t6
    print(f"{'PASS' if t6 else 'FAIL'}  test 6 RR coverage      {rr['with_rr']}/{rr['packets']} packets = {rr['fraction']:.1%} (min {a.rr_min:.0%}); "
          f"{rr['rr_count']} RR, median {rr['median_ms']:.0f} ms, {rr['outliers']} outliers > 20 %")

    for name, key, default_hz in (("h10_ecg.csv", "ecg", 130.0), ("h10_acc.csv", "acc", 100.0)):
        hz = float(((strap.get(key) or {}).get("chosen") or {}).get("sample_rate", default_hz))
        c = continuity(b, name, hz)
        t7 = c["max_gap_s"] <= a.gap_max_s and c["samples"] > 1
        ok = ok and t7
        print(f"{'PASS' if t7 else 'FAIL'}  test 7 {key} continuity  {c['samples']} samples over {c['duration_s']:.1f} s, "
              f"{c['achieved_hz']:.1f} Hz (chosen {hz:g}), max gap {c['max_gap_s'] * 1000:.0f} ms (max {a.gap_max_s * 1000:.0f})"
              + (f"; start-up transient excluded: {c['startup_trimmed']} samples spanning {c['startup_s']:.1f} s of Polar time" if c["startup_trimmed"] else ""))

    for name, key in (("h10_ecg.csv", "ecg"), ("h10_acc.csv", "acc")):
        d = drift(b, name)
        t8 = abs(d["slope_ppm"]) <= a.drift_max_ppm and d["n_packets"] >= 3
        ok = ok and t8
        print(f"{'PASS' if t8 else 'FAIL'}  test 8 {key} clock       {d['slope_ppm']:+.1f} ppm (max |rate| {a.drift_max_ppm:g}); "
              f"drift {d['drift_ms']:+.1f} ms over {d['span_s']:.0f} s, jitter p95 {d['jitter_p95_ms']:.1f} ms, {d['n_packets']} packets")

    e = ecg_offset_vs_audio(b)
    if e is None:
        print("info  electrode clap          no audio anchor / WAV in this bundle")
    elif not e["found"]:
        print(f"info  electrode clap          {e['reason']} (search: {e['search'].replace('_', ' ')})")
    else:
        print(f"info  electrode clap          largest ECG step {e['jerk_uv']:.0f} µV at {e['offset_ms']:+.1f} ms from the audio impulse "
              f"(sample {e['audio_sample']}; search: {e['search'].replace('_', ' ')})")
    s = e.get("ecg_side") if e else None
    if s is not None and not s["found"]:
        print(f"info  electrode clap, ECG    no electrode artifact in the {s['search'].replace('_', ' ')}")
    elif s is not None:
        print(f"info  electrode clap, ECG    {s['jerk_uv']:.0f} µV artifact at {s['offset_from_audio_ms']:+.0f} ms from the audio impulse "
              f"(search: {s['search'].replace('_', ' ')})" + ("" if s["same_event"] else
              " — NOT the same event: the audio impulse is something else (the knock?); mark the clap and clap once, alone"))
    print("\nSTEP 4 " + ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
