#!/usr/bin/env python3
"""clean.py — analysis signals from one session bundle, cleaned, for the lag fit, breathing rate and labels.

Usage: python3 eval/clean.py <bundle_dir> [--out DIR] [--spike-db 12] [--spike-ms 150] [--notch-hz 15]
                             [--rating-before 5] [--rating-after 15]

Runs AFTER the QA checks, which judge the raw capture (check_capture, check_qualification, rails); cleaning
would hide what they exist to catch. The bundle is never modified and NO AUDIO IS WRITTEN: outputs are small
derived signals, which are still participant data — default location ~/AudioRate-master/derived/<bundle>/clean/
(Data Management Plan §2), never the vault or git. This is not the model's front end (features/, frozen and
ported to the phone byte for byte); nothing here feeds the model's audio input.

Audio (times = seconds from WAV sample 0, the audio anchor):
  envelope   300–3000 Hz energy (design note §5), Hann frames at 20 per second, and 1 per second (power mean);
  notch      per protocol step, the strongest narrow line in 150–700 Hz of the quiet frames (the gaps between
             breaths), ≥ 4 dB above a ±200 Hz median, is removed ±`notch_hz` with its 2nd harmonic — the trainer
             (300 / 586 / 539 / 551 Hz so far, moving with load);
  spikes     20 Hz envelope values more than `spike_db` above a 3 s running median, in runs ≤ `spike_ms`, are
             replaced by the median and flagged (taps, cable knocks; breaths last ≥ 0.5 s and survive);
  masks      flags, never deletions: `clipped` (the second has > 1 % of samples on the rails, |int16| ≥ 32 766),
             `rating` (−before…+after s around every rpe mark; the ADR's default until spoken-rating data exists),
             `sync` (±2 s around knock and clap marks).
Heart rate: strap RR intervals, a beat rejected when > 20 % off its 9-beat local median, 1 Hz by interpolation.
RR is stamped at packet arrival (~1 s late); re-timing onto the ECG beats (HR-label ADR) is labels/ work.
Needs numpy. Writes audio_env_20hz.csv, audio_env_1hz.csv, hr_1hz.csv, clean.json.
"""
import argparse
import csv
import datetime
import json
import sys
import wave
from pathlib import Path

import numpy as np

try:
    from eval.check_capture import read_events_effective
except ModuleNotFoundError:  # run as a script
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.check_capture import read_events_effective

BAND_HZ = (300.0, 3000.0)
LINE_SEARCH_HZ = (150.0, 700.0)
LINE_MIN_DB = 4.0
ENV_HZ = 20
CLIP_FRACTION = 0.01
RAIL = 32766
SYNC_WINDOW_S = 2.0
FREE = {"knock", "clap", "speech", "note", "undo", "aborted", "recording_start", "session_end"}


def _steps(events, duration_s, t0):
    """[(name, start_s, end_s)] from the effective events; one 'recording' step when there are no step marks."""
    sec = lambda t: (t - t0) / 1e9
    marks = [(sec(t), l) for t, l, _ in events if l not in FREE and not l.startswith("rpe")]
    end = next((sec(t) for t, l, _ in events if l in ("session_end", "aborted")), duration_s)
    if not marks: return [("recording", 0.0, duration_s)]
    out = [("pre", 0.0, marks[0][0])] if marks[0][0] > 0 else []
    for (a, l), (b, _) in zip(marks, marks[1:] + [(end, None)]):
        out.append((l[:-6] if l.endswith("_start") else l, a, b))
    return out


def _band_power(frames, fs, mask_bins):
    win = np.hanning(frames.shape[1]).astype(np.float32)
    spec = np.abs(np.fft.rfft(frames * win, axis=1)) ** 2
    return (spec * mask_bins).sum(1) / (frames.shape[1] * float((win ** 2).sum()))


def detect_line(x, fs, lo_s, hi_s):
    """Strongest narrow line in 150–700 Hz of the quietest 20 % of 0.5 s frames in [lo_s, hi_s), or None."""
    n = int(fs // 2); a, b = int(lo_s * fs), int(hi_s * fs)
    if b - a < 30 * fs: return None
    seg = x[a:b][: (b - a) // n * n].reshape(-1, n)
    f = np.fft.rfftfreq(n, 1 / fs)
    band = ((f >= BAND_HZ[0]) & (f <= BAND_HZ[1])).astype(np.float32)
    e = _band_power(seg, fs, band)
    quiet = seg[e <= np.percentile(e, 20)]
    spec = (np.abs(np.fft.rfft(quiet * np.hanning(n), axis=1)) ** 2).mean(0)
    db = 10 * np.log10(spec + 1e-20)
    best, best_excess = None, LINE_MIN_DB
    df = f[1] - f[0]; half = int(200 / df)
    for k in np.flatnonzero((f >= LINE_SEARCH_HZ[0]) & (f <= LINE_SEARCH_HZ[1])):
        excess = db[k] - np.median(db[max(0, k - half):k + half + 1])
        if excess > best_excess: best, best_excess = float(f[k]), excess
    return best


def clean_bundle(bundle: Path, out: Path, spike_db=12.0, spike_ms=150.0, notch_hz=15.0, rating_before=5.0, rating_after=15.0):
    md = json.loads((bundle / "metadata.json").read_text())
    anchor = md["audio_anchor"]; t0 = anchor["host_time_ns"]
    with wave.open(str(bundle / ((md.get("audio") or {}).get("file") or "audio_A.wav")), "rb") as w:
        fs = w.getframerate(); raw = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2")
    x = raw.astype(np.float32) / 32768.0
    duration = len(x) / fs
    events = read_events_effective(bundle) if (bundle / "events.csv").exists() else []
    steps = _steps(events, duration, t0)
    lines = {name: detect_line(x, fs, a, b) for name, a, b in steps}

    hop = fs // ENV_HZ; nfr = len(x) // hop
    frames = x[: nfr * hop].reshape(nfr, hop)
    f = np.fft.rfftfreq(hop, 1 / fs)
    band = ((f >= BAND_HZ[0]) & (f <= BAND_HZ[1])).astype(np.float32)
    t = (np.arange(nfr) + 0.5) / ENV_HZ
    p_un = np.empty(nfr); p_no = np.empty(nfr)
    step_of = np.zeros(nfr, dtype=int)
    for i, (_, a, b) in enumerate(steps): step_of[(t >= a) & (t < b)] = i
    for i, (name, _, _) in enumerate(steps):
        sel = np.flatnonzero(step_of == i)
        if not len(sel): continue
        notched = band.copy()
        if lines[name]:
            for h in (lines[name], 2 * lines[name]): notched[np.abs(f - h) <= notch_hz] = 0
        for c in range(0, len(sel), 4096):
            idx = sel[c:c + 4096]
            p_un[idx] = _band_power(frames[idx], fs, band); p_no[idx] = _band_power(frames[idx], fs, notched)
    env_un = 10 * np.log10(p_un + 1e-20); env = 10 * np.log10(p_no + 1e-20)

    # spikes: short excursions above a 3 s running median
    k = 3 * ENV_HZ + 1
    med = np.median(np.lib.stride_tricks.sliding_window_view(np.pad(env, k // 2, mode="edge"), k), axis=1)
    above = env > med + spike_db; spike = np.zeros(nfr, bool); maxrun = max(1, int(round(spike_ms / 1000 * ENV_HZ)))
    i = 0
    while i < nfr:
        if above[i]:
            j = i
            while j < nfr and above[j]: j += 1
            if j - i <= maxrun: spike[i:j] = True
            i = j
        else: i += 1
    env_fixed = np.where(spike, med, env)

    # masks
    nsec = len(x) // fs
    rails = (np.abs(raw[: nsec * fs].astype(np.int32)).reshape(nsec, fs) >= RAIL).mean(1) if nsec else np.zeros(0)
    clipped_sec = rails > CLIP_FRACTION
    sec_of = np.minimum((t).astype(int), max(0, nsec - 1))
    clipped = clipped_sec[sec_of] if nsec else np.zeros(nfr, bool)
    sec = lambda tt: (tt - t0) / 1e9
    rating = np.zeros(nfr, bool); sync = np.zeros(nfr, bool)
    for tt, l, _ in events:
        s = sec(tt)
        if l.startswith("rpe"): rating |= (t >= s - rating_before) & (t <= s + rating_after)
        if l in ("knock", "clap"): sync |= np.abs(t - s) <= SYNC_WINDOW_S

    env20 = [{"t": round(float(t[i]), 3), "env_db": float(env_fixed[i]), "env_db_unnotched": float(env_un[i]),
              "spike_fixed": bool(spike[i]), "clipped": bool(clipped[i]), "rating": bool(rating[i]), "sync": bool(sync[i])}
             for i in range(nfr)]
    env1 = []
    for s in range(nfr // ENV_HZ):
        sl = slice(s * ENV_HZ, (s + 1) * ENV_HZ)
        env1.append({"t": s + 0.5, "env_db": float(10 * np.log10(np.mean(10 ** (env_fixed[sl] / 10)) + 1e-20)),
                     "clipped": bool(clipped[sl].any()), "rating": bool(rating[sl].any()), "sync": bool(sync[sl].any()),
                     "spikes": int(spike[sl].sum())})

    # heart rate from strap RR
    hr1, rejected = [], 0
    rr_path = bundle / "h10_rr.csv"
    if rr_path.exists():
        ta, rr = [], []
        with rr_path.open(newline="") as fh:
            for row in csv.DictReader(fh):
                if row.get("rr_ms"): ta.append(sec(int(row["arrival_host_ns"]))); rr.append(float(row["rr_ms"]))
        ta, rr = np.array(ta), np.array(rr)
        if len(rr):
            lm = np.array([np.median(rr[max(0, i - 4):i + 5]) for i in range(len(rr))])
            ok = np.abs(rr - lm) <= 0.2 * lm; rejected = int((~ok).sum())
            tb, hb = ta[ok], 60000.0 / rr[ok]
            for s in range(int(np.ceil(tb[0])), int(np.floor(tb[-1]))):
                inside = (ta >= s) & (ta < s + 1)
                hr1.append({"t": s + 0.5, "hr_bpm": float(np.interp(s + 0.5, tb, hb)),
                            "beats": int((inside & ok).sum()), "rejected": int((inside & ~ok).sum())})

    params = {"bundle": bundle.name, "made": datetime.datetime.now().isoformat(timespec="seconds"),
              "times": "seconds from WAV sample 0 (metadata.audio_anchor)", "sample_rate": fs,
              "band_hz": list(BAND_HZ), "env_rate_hz": ENV_HZ, "line_search_hz": list(LINE_SEARCH_HZ), "line_min_db": LINE_MIN_DB,
              "notch_halfwidth_hz": notch_hz, "lines_hz": lines, "steps": [[n, round(a, 3), round(b, 3)] for n, a, b in steps],
              "spike_db": spike_db, "spike_ms": spike_ms, "spike_frames": int(spike.sum()),
              "clipped_fraction": CLIP_FRACTION, "clipped_seconds": int(clipped_sec.sum()),
              "rating_window_s": [-rating_before, rating_after], "sync_window_s": SYNC_WINDOW_S,
              "hr": {"rule": "reject a beat > 20 % off its 9-beat local median", "rejected": rejected,
                     "note": "RR stamped at packet arrival (~1 s late); ECG re-timing is labels/ work"}}
    return {"env20": env20, "env1": env1, "hr1": hr1, "lines_hz": lines, "hr_rejected": rejected, "params": params}


def _write_csv(path, rows):
    with path.open("w", newline="") as f:
        if not rows: f.write(""); return
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys())); w.writeheader()
        for r in rows: w.writerow({k: (round(v, 3) if isinstance(v, float) else (int(v) if isinstance(v, bool) else v)) for k, v in r.items()})


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle"); p.add_argument("--out")
    p.add_argument("--spike-db", type=float, default=12.0); p.add_argument("--spike-ms", type=float, default=150.0)
    p.add_argument("--notch-hz", type=float, default=15.0)
    p.add_argument("--rating-before", type=float, default=5.0); p.add_argument("--rating-after", type=float, default=15.0)
    a = p.parse_args(argv)
    b = Path(a.bundle).expanduser().resolve()
    out = Path(a.out).expanduser() if a.out else Path.home() / "AudioRate-master" / "derived" / b.name / "clean"
    out.mkdir(parents=True, exist_ok=True)
    r = clean_bundle(b, out, a.spike_db, a.spike_ms, a.notch_hz, a.rating_before, a.rating_after)
    _write_csv(out / "audio_env_20hz.csv", r["env20"]); _write_csv(out / "audio_env_1hz.csv", r["env1"]); _write_csv(out / "hr_1hz.csv", r["hr1"])
    (out / "clean.json").write_text(json.dumps(r["params"], indent=2) + "\n")
    pr = r["params"]
    print(f"cleaned {b.name} → {out}")
    print("trainer line per step: " + ", ".join(f"{k} {v:.0f} Hz" if v else f"{k} none" for k, v in pr["lines_hz"].items()))
    print(f"spike frames fixed {pr['spike_frames']} · clipped seconds {pr['clipped_seconds']} · HR beats rejected {pr['hr']['rejected']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
