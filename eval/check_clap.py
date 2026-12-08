#!/usr/bin/env python3
"""check_clap.py — Phase 0 acceptance test 5: does the clap land at the same host time in
audio and IMU?

Usage: python3 eval/check_clap.py <bundle_dir> [--window-ms 1] [--search-ms 250] [--tol-ms 10] [--force-knock]

The knock test applies to the BUILT-IN microphone only: a wired or USB headset (EarPods, a boom) is not on the
phone body, so a knock is neither heard well nor felt, and the audio-to-IMU link is not what matters for a
worn mic — the electrode clap (check_strap.py) is. With `route_port_type` MicrophoneWired or USBAudio the
script prints "n/a" and exits 0; `--force-knock` runs the test anyway.

The impulse must be MECHANICAL on the phone — knock the phone body once with a knuckle near
the mic — so it appears in both the audio and the accelerometer. A hand clap in the air is
heard but not felt (E0923-2: 0.0025 g vs a 0.0011 g noise floor).

Audio: loudest 1 ms window (±1 s around the LAST `knock` event when events.csv has one, else the whole
       file) → sample of max |x| inside it → host time via the anchor; must reach -40 dBFS
       (WAV sample 0 is the anchor sample: t = anchor.host_time_ns + i / rate).
IMU:   accelerometer magnitude, largest jerk |a[i] − a[i−1]| within ±search_ms of the audio
       transient; the global largest jerk is printed too (a Stop tap usually wins globally).
       If the in-window jerk is under max(5× median jerk, 0.01 g) there is no IMU impulse → FAIL.
Offset = IMU − audio, ms. PASS when |offset| ≤ tol. Stdlib only; reads, never writes.
"""
import argparse
import csv
import json
import math
import struct
import sys
import wave
from pathlib import Path

IMPULSE_FLOOR_G = 0.01  # a knuckle knock is tens of mg; sensor noise jerk is ~1 mg

try:
    from eval.check_capture import read_imu, read_events_effective
except ModuleNotFoundError:  # run as a script (python3 eval/check_clap.py …) rather than as a module
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.check_capture import read_imu, read_events_effective


KNOCK_WINDOW_S = 1.0
KNOCK_ROUTES = {"MicrophoneBuiltIn"}   # the only input that is on the phone body
AUDIBLE_PEAK = int(10 ** (-40 / 20) * 32768)   # a knock must reach -40 dBFS peak to count as heard


def find_audio_clap(wav_path: Path, window_ms: float = 1.0, lo: int = 0, hi: int = None):
    """Loudest `window_ms` window in samples [lo, hi) (the whole file by default)."""
    with wave.open(str(wav_path), "rb") as w:
        rate, n = w.getframerate(), w.getnframes()
        x = struct.unpack("<%dh" % n, w.readframes(n))
    hi = n if hi is None else min(n, hi)
    lo = max(0, lo)
    win = max(1, int(rate * window_ms / 1000))
    energies = []
    for start in range(lo, hi, win):
        seg = x[start:start + win]
        energies.append((sum(v * v for v in seg), start))
    energies.sort(reverse=True)
    best_start = energies[0][1]
    runner_start = next((s for e, s in energies[1:] if abs(s - best_start) > 10 * win), best_start)

    def peak_in(start):
        seg = x[start:start + win]
        return start + max(range(len(seg)), key=lambda i: abs(seg[i]))

    best = peak_in(best_start)
    return best, peak_in(runner_start), rate, abs(x[best])


def knock_marks(bundle: Path):
    """Host times of the effective `knock` events (after undo), oldest first. [] without events.csv."""
    if not (bundle / "events.csv").exists():
        return []
    return [t for t, l, _ in read_events_effective(bundle) if l == "knock"]


def find_imu_clap(acc_rows, around_t_ns, search_ms):
    """Largest accelerometer jerk within ±search_ms of around_t_ns.
    Returns (t_ns, jerk_g, global_t_ns, global_jerk_g, median_jerk_g)."""
    mags = [math.sqrt(x * x + y * y + z * z) for _, x, y, z in acc_rows]
    jerks = [(abs(mags[i] - mags[i - 1]), i) for i in range(1, len(mags))]
    if not jerks:
        raise ValueError("fewer than two accelerometer samples")
    g_jerk, g_i = max(jerks)
    median = sorted(j for j, _ in jerks)[len(jerks) // 2]
    half = int(search_ms * 1e6)
    in_win = [(j, i) for j, i in jerks if abs(acc_rows[i][0] - around_t_ns) <= half]
    if not in_win:
        raise ValueError(f"no accelerometer samples within ±{search_ms:g} ms of the audio transient")
    w_jerk, w_i = max(in_win)
    return acc_rows[w_i][0], w_jerk, acc_rows[g_i][0], g_jerk, median


def clap_offset(bundle: Path, window_ms: float = 1.0, search_ms: float = 250.0):
    md = json.loads((bundle / "metadata.json").read_text())
    anchor = md["audio_anchor"]
    wav = bundle / ((md.get("audio") or {}).get("file") or "audio_A.wav")
    marks = knock_marks(bundle)
    mark = marks[-1] if marks else None   # the LAST knock: a retry after "heard ✗ / felt ✗" is the one that counts
    if mark is not None:   # search ±1 s around the knock the experimenter marked, not the whole file
        centre = int(round((mark - anchor["host_time_ns"]) / 1e9 * anchor["sample_rate"]))
        half = int(anchor["sample_rate"] * KNOCK_WINDOW_S)
        a_sample, a_runner, rate, a_peak = find_audio_clap(wav, window_ms, centre - half, centre + half)
        how = "knock_event"
    else:
        a_sample, a_runner, rate, a_peak = find_audio_clap(wav, window_ms)
        how = "loudest_impulse"

    def to_host_ns(sample):
        # WAV sample 0 was written from the anchor buffer, so file index i is anchor + i / rate.
        return anchor["host_time_ns"] + int(round(sample / anchor["sample_rate"] * 1e9))

    audio_t = to_host_ns(a_sample)
    rows = read_imu(bundle / "imu_A.csv")
    imu_t, imu_jerk, g_t, g_jerk, median = find_imu_clap(rows["acc"], audio_t, search_ms)
    return {
        "anchor": how,
        "knock_mark_ns": mark,
        "knock_marks": len(marks),
        "audio_peak": a_peak,
        "audio_impulse_present": a_peak >= AUDIBLE_PEAK,
        "audio_sample": a_sample,
        "audio_t_ns": audio_t,
        "audio_runner_up_sample": a_runner,
        "imu_t_ns": imu_t,
        "imu_jerk_g": imu_jerk,
        "imu_global_t_ns": g_t,
        "imu_global_jerk_g": g_jerk,
        "imu_median_jerk_g": median,
        "imu_impulse_present": imu_jerk >= max(5 * median, IMPULSE_FLOOR_G),
        "offset_ms": (imu_t - audio_t) / 1e6,
        "wav_rate": rate,
    }


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle")
    p.add_argument("--window-ms", type=float, default=1.0)
    p.add_argument("--search-ms", type=float, default=250.0)
    p.add_argument("--tol-ms", type=float, default=10.0)
    p.add_argument("--force-knock", action="store_true", help="run the knock test even on a wired or USB mic route")
    a = p.parse_args(argv)
    bundle = Path(a.bundle).expanduser().resolve()
    route = ((json.loads((bundle / "metadata.json").read_text()).get("readbacks") or {}).get("route_port_type"))
    if route not in KNOCK_ROUTES and not a.force_knock:
        print(f"n/a            knock test not applicable: input route {route} is not on the phone body — "
              f"the electrode clap in check_strap.py is the sync for a worn mic (--force-knock to run it anyway)")
        return 0
    r = clap_offset(bundle, a.window_ms, a.search_ms)
    ok = r["audio_impulse_present"] and r["imu_impulse_present"] and abs(r["offset_ms"]) <= a.tol_ms
    print(f"search         {r['anchor'].replace('_', ' ')}" + (f" (±1 s around the last of {r['knock_marks']} knock mark{'s' if r['knock_marks'] != 1 else ''})" if r["anchor"] == "knock_event" else " (no knock mark in events.csv)"))
    if not r["audio_impulse_present"]:
        print(f"no audible knock (peak {r['audio_peak']} < {AUDIBLE_PEAK}, i.e. below -40 dBFS) — knock the phone body, held in the hand")
    print(f"audio impulse  sample {r['audio_sample']} ({r['audio_sample'] / r['wav_rate']:.3f} s) → host {r['audio_t_ns']} ns"
          f"   (runner-up sample {r['audio_runner_up_sample']})")
    print(f"imu impulse    host {r['imu_t_ns']} ns, jerk {r['imu_jerk_g']:.4f} g within ±{a.search_ms:g} ms"
          f"   (median jerk {r['imu_median_jerk_g']:.4f} g; global max {r['imu_global_jerk_g']:.4f} g at "
          f"{(r['imu_global_t_ns'] - r['audio_t_ns']) / 1e6:+.0f} ms)")
    if not r["imu_impulse_present"]:
        print("no IMU impulse near the audio transient (< max(5× median jerk, 0.01 g)) — knock the phone body, do not clap in the air")
    print(f"offset         {r['offset_ms']:+.1f} ms (imu − audio)   tolerance ±{a.tol_ms:g} ms → {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
