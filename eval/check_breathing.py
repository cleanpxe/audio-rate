#!/usr/bin/env python3
"""check_breathing.py — breathing rate from the H10's ECG and chest accelerometer, per protocol step.

Usage: python3 eval/check_breathing.py <bundle_dir> [--window-s 120] [--manual rest=12 --manual stage_3=34 …] [--tol 3]

The belt decision ([[Decision - Breathing-rate reference H10 first belt conditional]], 2026-09-16): derive a
breathing-rate trace from the ECG and one from the accelerometer, compare each with a manual count over
≥ 2 min at rest and at the top stage; if EITHER stays within ±3 br/min, no belt is bought.

Per step (events.csv, the last `window_s` seconds of every step at least that long):
  EDR  ECG-derived respiration: R-peak amplitude modulation (the R wave grows and shrinks with lung volume);
       the beat-by-beat amplitude series is resampled to 4 Hz and its strongest 0.08–0.75 Hz line is the rate.
  RSA  the same from the RR-interval series (respiratory sinus arrhythmia) — reported, not judged: RSA fades
       above ~100 bpm, so it is a rest-only cross-check.
  ACC  chest accelerometer: each axis mean-removed and block-averaged to 4 Hz; the axis with the strongest
       0.08–0.75 Hz line gives the rate. Pedalling at 50–60 rpm (0.83–1.0 Hz) sits just above the band; a
       strong 0.75–2 Hz line is reported as a cadence warning.
LOCKED LOW: a trace under 10 br/min in a step whose HR is ≥ 15 bpm above the rest step's is flagged — while
pedalling both H10 traces can lock near the bottom of the band (P03, 10-14: 5–9 br/min in warm-up, stage 1 and
the bout while the audio said 20–26; cause not yet known). A flagged trace is printed with ⚠ and cannot pass a
hand count. Rest is never flagged; without a rest step the check is skipped (`locked_low` is None).
`--manual label=brpm` gives the hand count for a step; the step PASSES when either trace is within `tol`.
With manual counts the exit code is 0 only if every counted step passes (else 1: the belt). Without counts
the script reports only. Stdlib only; reads, never writes.
"""
import argparse
import json
import math
import statistics
import sys
from pathlib import Path

try:
    from eval.check_capture import read_strap_stream, startup_trim, read_events_effective
except ModuleNotFoundError:  # run as a script
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.check_capture import read_strap_stream, startup_trim, read_events_effective

BAND_HZ = (0.08, 0.75)          # 4.8–45 br/min
CADENCE_HZ = (0.75, 2.0)
GRID_HZ = 0.005
RESAMPLE_HZ = 4.0
FREE_LABELS = {"knock", "clap", "speech", "note", "undo", "aborted", "recording_start", "session_end"}
LOCKED_LOW_BRPM = 10.0          # a judged trace under this while exercising is not a breathing rate...
EXERCISE_HR_ABOVE_REST = 15.0   # ...where exercising = the step's HR at least this far above the rest step's


# ---- spectrum -------------------------------------------------------------------------------------------

def dominant_hz(series, hz, lo=BAND_HZ[0], hi=BAND_HZ[1]):
    """Strongest line in [lo, hi] of a mean-removed, Hann-windowed series sampled at `hz`: (freq, power)."""
    n = len(series)
    if n < 8: return None, 0.0
    mean = sum(series) / n
    x = [(v - mean) * (0.5 - 0.5 * math.cos(2 * math.pi * i / n)) for i, v in enumerate(series)]
    best, best_p = None, 0.0
    f = lo
    while f <= hi + 1e-9:
        w = 2 * math.pi * f / hz
        re = sum(v * math.cos(w * i) for i, v in enumerate(x)); im = sum(v * math.sin(w * i) for i, v in enumerate(x))
        p = re * re + im * im
        if p > best_p: best, best_p = f, p
        f += GRID_HZ
    return best, best_p


def resample_events(times_s, values, hz=RESAMPLE_HZ):
    """Irregular (t, v) samples → linear interpolation on a `hz` grid from the first to the last time."""
    if len(times_s) < 3: return []
    out = []; j = 0; t = times_s[0]
    while t <= times_s[-1]:
        while j + 1 < len(times_s) and times_s[j + 1] < t: j += 1
        if j + 1 < len(times_s):
            t0, t1 = times_s[j], times_s[j + 1]; a = (t - t0) / (t1 - t0) if t1 > t0 else 0.0
            out.append(values[j] + a * (values[j + 1] - values[j]))
        else:
            out.append(values[j])
        t += 1.0 / hz
    return out


# ---- ECG -----------------------------------------------------------------------------------------------

def r_peaks(ecg_uv, hz, refractory_s=0.25):
    """[(index, amplitude_uv)] — local maxima of the wander-removed ECG above half its 99.5th percentile; two
    closer than `refractory_s` keep the larger. Until 2026-10-25 the bar was 40 % of the 95th percentile with a
    jump past each peak: the bar could sit at the noise level, noise maxima between beats were counted (a 70 bpm
    synthetic rest read 153 bpm, RSA 26 br/min), and a noise maximum just before a beat jumped over the R wave."""
    n = len(ecg_uv)
    if n < int(hz): return []
    k = max(1, int(0.2 * hz)); half = k // 2
    cs = [0.0]
    for v in ecg_uv: cs.append(cs[-1] + v)
    detr = []
    for i in range(n):
        a, b = max(0, i - half), min(n, i + half + 1)
        detr.append(ecg_uv[i] - (cs[b] - cs[a]) / (b - a))
    thresh = 0.5 * sorted(detr)[int(0.995 * (n - 1))]
    if thresh <= 0: return []
    r = max(1, int(refractory_s * hz)); peaks = []
    for i in range(1, n - 1):
        if detr[i] > thresh and detr[i] >= detr[i - 1] and detr[i] >= detr[i + 1]:
            if peaks and i - peaks[-1][0] < r:
                if detr[i] > peaks[-1][1]: peaks[-1] = (i, detr[i])          # the top of this QRS
            else:
                peaks.append((i, detr[i]))
    return peaks


def edr_rate(beats):
    """beats = [(t_s, amplitude)] → breaths per minute from the amplitude modulation, or None."""
    if len(beats) < 10: return None
    series = resample_events([t for t, _ in beats], [a for _, a in beats])
    f, _ = dominant_hz(series, RESAMPLE_HZ)
    return 60.0 * f if f else None


def rsa_rate(beat_times_s):
    if len(beat_times_s) < 11: return None
    mids = [(a + b) / 2 for a, b in zip(beat_times_s, beat_times_s[1:])]
    rr = [b - a for a, b in zip(beat_times_s, beat_times_s[1:])]
    f, _ = dominant_hz(resample_events(mids, rr), RESAMPLE_HZ)
    return 60.0 * f if f else None


# ---- ACC -----------------------------------------------------------------------------------------------

def block_average(series, hz, out_hz=RESAMPLE_HZ):
    k = max(1, int(round(hz / out_hz)))
    return [sum(series[i:i + k]) / k for i in range(0, len(series) - k + 1, k)]


def acc_rate(series, hz):
    """One axis (any units) → breaths per minute from its strongest 0.08–0.75 Hz line, or None."""
    f, _ = dominant_hz(block_average(series, hz), RESAMPLE_HZ)
    return 60.0 * f if f else None


def acc_best_axis(axes, hz):
    """axes = {name: series} → (name, brpm, cadence_hz_or_None) for the axis with the strongest breathing line."""
    best = None
    for name, s in axes.items():
        ds = block_average(s, hz)
        f, p = dominant_hz(ds, RESAMPLE_HZ)
        if f and (best is None or p > best[3]): best = (name, 60.0 * f, ds, p)
    if best is None: return None, None, None
    cf, cp = dominant_hz(best[2], RESAMPLE_HZ, *CADENCE_HZ)
    return best[0], best[1], (cf if cf and cp > best[3] else None)


# ---- bundle --------------------------------------------------------------------------------------------

def steps_from_events(bundle: Path):
    """[(label, start_host_ns, end_host_ns)] for the protocol steps (free labels and rpe marks skipped)."""
    ev = read_events_effective(bundle)
    marks = [(t, l) for t, l, _ in ev if l not in FREE_LABELS and not l.startswith("rpe")]
    end = next((t for t, l, _ in ev if l in ("session_end", "aborted")), ev[-1][0])
    out = []
    for (t, l), nxt in zip(marks, marks[1:] + [(end, None)]):
        out.append((l[:-6] if l.endswith("_start") else l, t, nxt[0]))
    return out


def breathing_by_step(bundle: Path, window_s=120.0):
    md = json.loads((bundle / "metadata.json").read_text())
    strap = md.get("strap") or {}
    ecg_hz = float(((strap.get("ecg") or {}).get("chosen") or {}).get("sample_rate", 130))
    acc_hz = float(((strap.get("acc") or {}).get("chosen") or {}).get("sample_rate", 100))
    ecg = read_strap_stream(bundle / "h10_ecg.csv"); ecg = ecg[startup_trim(ecg)[0]:]
    acc = read_strap_stream(bundle / "h10_acc.csv"); acc = acc[startup_trim(acc)[0]:]
    out = {}
    for label, a, b in steps_from_events(bundle):
        if (b - a) / 1e9 < window_s: continue
        lo = b - int(window_s * 1e9)
        # Arrival time only picks the window (packets arrive ~0.5 s apart, fine for 120 s). Inside it every
        # sample is timed by its Polar timestamp: the H10 sends ECG in packets of 73 samples that share one
        # arrival time, and timing beats by arrival turned every step into the packet rate (P03, 10-14).
        e = [(polar, v[0]) for t, polar, v in ecg if lo <= t < b]
        x = [v for t, _, v in acc if lo <= t < b]
        if len(e) < window_s * ecg_hz * 0.5 or len(x) < window_s * acc_hz * 0.5: continue
        t0 = e[0][0]; uv = [v for _, v in e]
        peaks = r_peaks(uv, ecg_hz)
        beats = [((e[i][0] - t0) / 1e9, amp) for i, amp in peaks]
        hr = 60.0 / statistics.median(b2 - a2 for (a2, _), (b2, _) in zip(beats, beats[1:])) if len(beats) > 2 else None
        axis, acc_brpm, cadence = acc_best_axis({"x": [v[0] for v in x], "y": [v[1] for v in x], "z": [v[2] for v in x]}, acc_hz)
        out[label] = {"seconds": window_s, "beats": len(beats), "hr_bpm": hr,
                      "edr_brpm": edr_rate(beats), "rsa_brpm": rsa_rate([t for t, _ in beats]),
                      "acc_axis": axis, "acc_brpm": acc_brpm, "cadence_hz": cadence}
    rest_hr = (out.get("rest") or {}).get("hr_bpm")
    for label, s in out.items():
        s["locked_low"] = [] if label == "rest" else locked_low(s, rest_hr)
    return out


def locked_low(step, rest_hr):
    """The judged traces ("edr", "acc") reading under LOCKED_LOW_BRPM while HR is ≥ EXERCISE_HR_ABOVE_REST above
    rest; None when there is no rest HR or no HR for the step to compare."""
    if rest_hr is None or step["hr_bpm"] is None: return None
    if step["hr_bpm"] < rest_hr + EXERCISE_HR_ABOVE_REST: return []
    return [k for k in ("edr", "acc") if step[f"{k}_brpm"] is not None and step[f"{k}_brpm"] < LOCKED_LOW_BRPM]


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle")
    p.add_argument("--window-s", type=float, default=120.0)
    p.add_argument("--manual", action="append", default=[], help="label=breaths_per_min from a hand count, e.g. rest=12")
    p.add_argument("--tol", type=float, default=3.0)
    a = p.parse_args(argv)
    manual = {}
    for m in a.manual:
        k, v = m.split("=", 1); manual[k.strip()] = float(v)
    r = breathing_by_step(Path(a.bundle).expanduser().resolve(), a.window_s)
    fmt = lambda v: f"{v:5.1f}" if v is not None else "   — "
    print(f"breathing rate per step (last {a.window_s:.0f} s of each step; br/min)")
    print(f"{'step':14s} {'HR':>5s} {'EDR':>6s} {'RSA':>6s} {'ACC':>6s} axis  manual  verdict")
    ok = True
    for label, s in r.items():
        line = f"{label:14s} {fmt(s['hr_bpm'])} {fmt(s['edr_brpm'])} {fmt(s['rsa_brpm'])} {fmt(s['acc_brpm'])}  {s['acc_axis'] or '-'}"
        locked = s["locked_low"] or []
        if label in manual:
            cands = [s[f"{k}_brpm"] for k in ("edr", "acc") if s[f"{k}_brpm"] is not None and k not in locked]
            best = min((abs(v - manual[label]) for v in cands), default=None)
            passed = best is not None and best <= a.tol
            ok = ok and passed
            line += f"   {manual[label]:5.1f}  {'PASS' if passed else 'FAIL'} (closest trace {best:.1f} off, tol {a.tol:g})" if best is not None else f"   {manual[label]:5.1f}  FAIL (no usable trace)"
        if locked:
            line += f"   ⚠ {', '.join(k.upper() for k in locked)} locked low (< {LOCKED_LOW_BRPM:g} br/min while HR is ≥ {EXERCISE_HR_ABOVE_REST:g} bpm above rest): not a breathing rate"
        if s["cadence_hz"]:
            line += f"   ⚠ cadence line at {s['cadence_hz']:.2f} Hz ({s['cadence_hz'] * 60:.0f} rpm) stronger than the breathing line"
        print(line)
    if manual:
        print("\nBELT CHECK " + ("PASS — no belt" if ok else "FAIL — both traces miss a counted step; a belt goes on"))
        return 0 if ok else 1
    print("\n(no --manual counts given: report only)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
