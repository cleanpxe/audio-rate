#!/usr/bin/env python3
"""plot_noise.py — noise-level figures from one session bundle (Assignment 1, Part II question 4).

Usage: python3 eval/plot_noise.py <bundle_dir> [--out DIR] [--frame-ms 100] [--band 200 4000] [--fmax 4000]

Figure 1, audio (noise_audio.png):
  (a) level by protocol step: distribution of frame RMS (dBFS) per runbook step; the 5th percentile is
      the step's floor (what the mic hears between breaths), the 95th the breath peaks;
  (b) spectra, dB re full scale per bin: the quietest 10 s of the session (the measured noise floor),
      the stage-2 breath bursts, and the stage-2 gaps between breaths; the breath band is shaded and the
      strongest feature in 150–600 Hz is marked when it stands ≥ 4 dB above a ±200 Hz median baseline
      (the trainer, if it is there); steps shorter than 10 s are not drawn.
Figure 2, strap (noise_strap.png):
  (c) ECG in the quietest usable step (rest ≥ 10 s, else recovery 2, else the reference): 5 s with the
      R-peaks, and the noise RMS in µV measured in the T-to-P stretch of each beat, detrended per beat;
  (d) RR glitch rate per step: beats more than 20 % off their local median, as a percentage.
Prints every number it draws so they can be quoted in measurement units. Derived figures only.
Needs numpy + matplotlib; reads the bundle, never writes into it.
"""
import argparse
import math
import sys
import wave
from pathlib import Path

try:
    import numpy as np
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except ModuleNotFoundError as e:
    sys.exit(f"{e.name} is not installed — run: python3 -m pip install numpy matplotlib")

try:
    from eval.plot_assignment1 import Bundle, FONT, FULL_SCALE, STAGE_LABELS, db, local_median
except ModuleNotFoundError:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.plot_assignment1 import Bundle, FONT, FULL_SCALE, STAGE_LABELS, db, local_median

STEP_ORDER = ["rest", "ref", "practice", "warmup", "stage_1", "stage_2", "stage_3", "stage_4",
              "recovery1", "bout", "recovery2"]


# --- segments and frame levels --------------------------------------------------------------
def steps(b: Bundle):
    """[(name, start_ns, end_ns)] from the effective events, in session order; the last step ends at session_end
    or the end of the audio."""
    marks = [(t, l) for t, l, _ in b.events if l in STAGE_LABELS]
    marks.sort()
    end_audio = b.host_at(b.frames)
    out = []
    for i, (t, l) in enumerate(marks):
        if l == "session_end":
            continue
        nxt = marks[i + 1][0] if i + 1 < len(marks) else end_audio
        out.append((l.replace("_start", ""), t, min(nxt, end_audio)))
    return out


def frame_levels(b: Bundle, frame_s: float):
    """RMS per frame (dBFS) over the whole file, read second by second. Returns (t_s, level_db)."""
    n = max(1, int(round(b.rate * frame_s)))
    levels, carry = [], np.zeros(0)
    with wave.open(str(b.wav), "rb") as w:
        while True:
            raw = w.readframes(b.rate)
            if not raw:
                break
            x = np.concatenate([carry, np.frombuffer(raw, dtype="<i2").astype(np.float64) / FULL_SCALE])
            k = len(x) // n
            if k:
                fr = x[:k * n].reshape(k, n)
                levels.extend(np.sqrt(np.mean(fr * fr, axis=1)))
            carry = x[k * n:]
    lv = db(levels)
    return (np.arange(len(lv)) + 0.5) * frame_s, lv


def quietest_window(t_s, lv, frame_s, win_s=10.0):
    k = max(1, int(round(win_s / frame_s)))
    if len(lv) < k:
        return 0.0, float(np.mean(lv))
    lin = 10 ** (lv / 10)
    c = np.convolve(lin, np.ones(k) / k, mode="valid")
    i = int(np.argmin(c))
    return t_s[i] - frame_s / 2, 10 * math.log10(c[i])


def spectrum_db(x, rate, nfft=4096):
    """Averaged Hann-windowed magnitude spectrum in dB re full scale per bin (a full-scale sine → 0 dBFS)."""
    hop = nfft // 2
    if len(x) < nfft:
        x = np.pad(x, (0, nfft - len(x)))
    win = np.hanning(nfft)
    n = 1 + (len(x) - nfft) // hop
    idx = np.arange(nfft)[None, :] + hop * np.arange(n)[:, None]
    mag = np.abs(np.fft.rfft(x[idx] * win, axis=1)) * (2.0 / win.sum())
    return np.fft.rfftfreq(nfft, 1.0 / rate), db(np.sqrt(np.mean(mag ** 2, axis=0)))


LINE_DB = 4.0   # a line or bump is drawn when it stands this far above the wide-neighbourhood baseline


def find_line(f, S, lo=150.0, hi=600.0, smooth_bins=3, base_hz=200.0):
    """Strongest narrow feature in [lo, hi]: the smoothed spectrum minus a median baseline taken over
    ±base_hz (wide enough that a broad trainer bump is not erased). Returns (f0, level_db, height_db)."""
    k = np.ones(smooth_bins) / smooth_bins
    Ss = np.convolve(S, k, mode="same")
    win = (f >= lo) & (f <= hi)
    if not win.any():
        return None
    best = None
    for i in np.where(win)[0]:
        nb = (f >= f[i] - base_hz) & (f <= f[i] + base_hz) & (np.abs(f - f[i]) > 15)
        h = Ss[i] - float(np.median(Ss[nb]))
        if best is None or h > best[2]:
            best = (float(f[i]), float(Ss[i]), float(h))
    return best


def frames_by_level(b: Bundle, t_s, lv, frame_s, start_ns, end_ns, pick, n_frames=40):
    """Concatenate the n loudest ('high') or quietest ('low') frames of a step into one array for a spectrum."""
    t0 = (start_ns - b.anchor_ns) / 1e9; t1 = (end_ns - b.anchor_ns) / 1e9
    m = (t_s >= t0) & (t_s < t1)
    idx = np.where(m)[0]
    if len(idx) == 0:
        return np.zeros(0)
    order = idx[np.argsort(lv[idx])]
    chosen = order[-n_frames:] if pick == "high" else order[:n_frames]
    n = int(round(b.rate * frame_s))
    parts = []
    for i in sorted(chosen):
        _, x = b.read_audio(int(round((t_s[i] - frame_s / 2) * b.rate)), n)
        parts.append(x)
    return np.concatenate(parts) if parts else np.zeros(0)


# --- strap ------------------------------------------------------------------------------------
def r_peaks(uv, hz, refractory_s=0.25):
    """Crude R-peak picker for a short clean window: local maxima above half the window's max, refractory gap."""
    thr = 0.5 * np.max(uv) if len(uv) else 0
    peaks, last = [], -1e9
    for i in range(1, len(uv) - 1):
        if uv[i] >= thr and uv[i] >= uv[i - 1] and uv[i] >= uv[i + 1] and (i - last) / hz >= refractory_s:
            peaks.append(i); last = i
    return np.array(peaks, dtype=int)


def ecg_baseline(uv, hz, peaks, lo=0.60, hi=0.82):
    """Noise in the T-to-P stretch: for each beat, the samples from lo to hi of the way to the next R-peak
    (after the T wave, before the next P wave), each stretch detrended by its own line so baseline wander
    is not counted. Returns (RMS in µV, mask of the samples used)."""
    mask = np.zeros(len(uv), dtype=bool)
    resid = []
    for a, b_ in zip(peaks, peaks[1:]):
        i0, i1 = a + int(lo * (b_ - a)), a + int(hi * (b_ - a))
        if i1 - i0 < 4:
            continue
        seg = uv[i0:i1]
        x = np.arange(len(seg))
        fit = np.polyval(np.polyfit(x, seg, 1), x)
        resid.append(seg - fit)
        mask[i0:i1] = True
    if not resid:
        return float("nan"), mask
    r = np.concatenate(resid)
    return float(np.sqrt(np.mean(r ** 2))), mask


def quiet_stretch(segs, min_s=10.0):
    """The step to measure ECG noise in: seated rest if it is long enough, else the last recovery, else the
    reference minute. (The 17:03 procedure-test bundle had 1.7 s of 'rest'.)"""
    for want in ("rest", "recovery2", "recovery1", "ref"):
        for name, s, e in segs:
            if name == want and (e - s) / 1e9 >= min_s:
                return name, s, e
    return None


def rr_glitch_by_step(b: Bundle, segs):
    out = []
    if b.hr is None:
        return out
    bpm = b.hr["bpm"]; t = b.hr["host_ns"]
    lm = local_median(bpm)
    bad = np.abs(bpm - lm) > 0.2 * lm
    for name, s, e in segs:
        if (e - s) / 1e9 < 10.0:   # same rule as the audio panel: a step under 10 s is not a distribution
            continue
        m = (t >= s) & (t < e)
        n = int(m.sum())
        out.append((name, n, int(bad[m].sum()), 100.0 * bad[m].sum() / n if n else float("nan")))
    return out


# --- figures ----------------------------------------------------------------------------------
def figure_audio(b: Bundle, segs, t_s, lv, frame_s, band, fmax):
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(15, 5.6), gridspec_kw={"width_ratios": [1.1, 1.3]})
    # (a) level by step
    names, data, floors, peaks, skipped = [], [], [], [], []
    for name, s, e in segs:
        t0 = (s - b.anchor_ns) / 1e9; t1 = (e - b.anchor_ns) / 1e9
        m = (t_s >= t0) & (t_s < t1)
        if m.sum() * frame_s < 10.0:   # a step shorter than 10 s is not a distribution
            skipped.append((name, m.sum() * frame_s))
            continue
        names.append(name); data.append(lv[m])
        floors.append(float(np.percentile(lv[m], 5))); peaks.append(float(np.percentile(lv[m], 95)))
    if data:
        ax1.boxplot(data, tick_labels=names, whis=(5, 95), showfliers=False, widths=0.6,
                    medianprops={"color": "#b03a2e"}, boxprops={"color": "#333333"})
        ax1.plot(range(1, len(names) + 1), floors, "v", color="#1f4e79", label="5th percentile = floor")
        ax1.plot(range(1, len(names) + 1), peaks, "^", color="#b03a2e", label="95th percentile = breath peaks")
        ax1.legend(loc="lower right", fontsize=FONT - 2)
        ax1.tick_params(axis="x", rotation=35)
    ax1.set_ylabel(f"Level, RMS per {frame_s * 1000:.0f} ms frame (dBFS)")
    ax1.set_title(f"{b.code} — level by protocol step")
    ax1.grid(alpha=0.3)
    # (b) spectra
    q_t, q_db = quietest_window(t_s, lv, frame_s)
    _, xq = b.read_audio(int(q_t * b.rate), int(10 * b.rate))
    curves = [(f"quietest 10 s (t = {q_t / 60:.1f} min), {q_db:.1f} dBFS", xq, "#1f4e79")]
    st2 = next(((s, e) for n, s, e in segs if n == "stage_2"), None)
    if st2:
        curves.append(("stage 2, breath bursts (loudest frames)", frames_by_level(b, t_s, lv, frame_s, *st2, "high"), "#b03a2e"))
        curves.append(("stage 2, gaps between breaths (quietest frames)", frames_by_level(b, t_s, lv, frame_s, *st2, "low"), "#e0a040"))
    ax2.axvspan(band[0], band[1], color="#dddddd", alpha=0.5, label=f"breath band {band[0]}–{band[1]} Hz")
    line_info = None
    for label, x, color in curves:
        if len(x) < 4096:
            continue
        f, S = spectrum_db(x, b.rate)
        keep = (f >= 20) & (f <= fmax)
        ax2.semilogx(f[keep], S[keep], lw=1.0, color=color, label=label)
        if line_info is None and len(x) >= 4096 and label.startswith("stage 2, gaps"):
            line_info = find_line(f, S)
    if line_info and line_info[2] >= LINE_DB:
        f0, lvl, prom = line_info
        ax2.axvline(f0, color="#555555", ls=":", lw=1)
        ax2.annotate(f"line {f0:.0f} Hz, {prom:.0f} dB above its surroundings", (f0, lvl), xytext=(f0 * 1.8, lvl - 6),
                     fontsize=FONT - 2, arrowprops={"arrowstyle": "->", "color": "#555555"})
    ax2.set_xlabel("Frequency (Hz)"); ax2.set_ylabel("Level per bin (dBFS, Hann 4096)")
    ax2.set_title("Spectra: measured floor vs breath signal")
    ax2.legend(fontsize=FONT - 2, loc="lower left"); ax2.grid(alpha=0.3, which="both")
    lo, hi = ax2.get_ylim(); ax2.set_ylim(lo - 12, hi + 4)   # room for the legend below the floor curves
    fig.tight_layout()
    report = {"steps": list(zip(names, floors, peaks)), "skipped": skipped, "quietest_t_s": q_t, "quietest_dbfs": q_db,
              "line": line_info}
    return fig, report


def figure_strap(b: Bundle, segs):
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(15, 5.4), gridspec_kw={"width_ratios": [1.4, 1]})
    report = {}
    rest = quiet_stretch(segs)
    if b.ecg is not None and rest:
        name, s, e = rest
        s = s + int(min(90e9, max(0, (e - s) - 5e9)))   # 90 s in (past dry electrodes), or as late as fits
        m = (b.ecg["host_ns"] >= s) & (b.ecg["host_ns"] <= s + 5e9)
        if m.sum() < 100:
            m = (b.ecg["host_ns"] >= rest[1]) & (b.ecg["host_ns"] <= rest[1] + 5e9)
        uv = b.ecg["uv"][m]; t = (b.ecg["host_ns"][m] - b.ecg["host_ns"][m][0]) / 1e9
        pk = r_peaks(uv, b.ecg["hz"])
        base_rms, mask = ecg_baseline(uv, b.ecg["hz"], pk)
        ax1.plot(t, uv, lw=0.8, color="#1f4e79", label="ECG")
        ax1.plot(t[pk], uv[pk], "o", ms=4, color="#b03a2e", label="R-peaks")
        ax1.plot(t[mask], uv[mask], ".", ms=2, color="#e0a040", label="baseline samples used for noise")
        amp = float(np.median(uv[pk])) if len(pk) else float("nan")
        ax1.set_title(f"{b.code} — ECG, {name}: R-peak ≈ {amp:.0f} µV, noise {base_rms:.0f} µV RMS in the T-to-P stretch "
                      f"(ratio {amp / base_rms:.0f}:1)" if base_rms == base_rms and base_rms > 0 else f"ECG, {name}")
        report["ecg_step"] = name
        ax1.set_xlabel("Time (s)"); ax1.set_ylabel("ECG (µV)"); ax1.grid(alpha=0.3)
        ax1.legend(fontsize=FONT - 2, loc="upper center", ncol=3, bbox_to_anchor=(0.5, -0.22), frameon=False)
        report["ecg"] = {"r_peak_uv": amp, "baseline_rms_uv": base_rms, "n_peaks": int(len(pk))}
    else:
        ax1.text(0.5, 0.5, "no ECG, or no quiet step of ≥ 10 s (rest / recovery2 / ref)", ha="center", transform=ax1.transAxes)
    gl = rr_glitch_by_step(b, segs)
    if gl:
        names = [g[0] for g in gl]; pct = [g[3] for g in gl]
        ax2.bar(names, pct, color="#b03a2e")
        for i, g in enumerate(gl):
            ax2.text(i, (pct[i] if pct[i] == pct[i] else 0) + 0.2, f"{g[2]}/{g[1]}", ha="center", fontsize=FONT - 3)
        ax2.tick_params(axis="x", rotation=35)
        top = max([v for v in pct if v == v] + [1.0]); ax2.set_ylim(0, top * 1.3)
        ax2.set_ylabel("Beats > 20 % off local median (%)"); ax2.set_title("RR glitch rate by step"); ax2.grid(alpha=0.3, axis="y")
        report["rr"] = gl
    else:
        ax2.text(0.5, 0.5, "no h10_rr.csv", ha="center", transform=ax2.transAxes)
    fig.tight_layout()
    return fig, report


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle")
    p.add_argument("--out", default=None)
    p.add_argument("--frame-ms", type=float, default=100.0)
    p.add_argument("--band", type=float, nargs=2, default=(200.0, 4000.0))
    p.add_argument("--fmax", type=float, default=4000.0)
    p.add_argument("--dpi", type=int, default=150)
    a = p.parse_args(argv)
    plt.rcParams.update({"font.size": FONT, "axes.titlesize": FONT + 1, "axes.labelsize": FONT})
    b = Bundle(Path(a.bundle).expanduser().resolve())
    out = Path(a.out) if a.out else Path("figures") / b.path.name
    out.mkdir(parents=True, exist_ok=True)
    segs = steps(b)
    if not segs:
        sys.exit("no runbook events in events.csv — the step panels need them")
    frame_s = a.frame_ms / 1000.0
    t_s, lv = frame_levels(b, frame_s)

    fig, ra = figure_audio(b, segs, t_s, lv, frame_s, a.band, a.fmax)
    f1 = out / "noise_audio.png"; fig.savefig(f1, dpi=a.dpi); plt.close(fig); print(f"wrote {f1}")
    fig, rs = figure_strap(b, segs)
    f2 = out / "noise_strap.png"; fig.savefig(f2, dpi=a.dpi); plt.close(fig); print(f"wrote {f2}")

    print(f"\n{b.code} · audio {b.rate} Hz · frame {a.frame_ms:g} ms")
    print(f"quietest 10 s: {ra['quietest_dbfs']:.1f} dBFS at t = {ra['quietest_t_s']:.0f} s  ← the measured noise floor")
    print("step            floor(p5) dBFS   peaks(p95) dBFS   signal-to-floor dB")
    for n, fl, pk in ra["steps"]:
        print(f"{n:<15} {fl:>14.1f} {pk:>17.1f} {pk - fl:>20.1f}")
    for n, secs in ra["skipped"]:
        print(f"step {n}: only {secs:.1f} s, not drawn")
    if ra["line"]:
        f0, lvl, prom = ra["line"]
        print(f"strongest feature in the stage-2 gaps, 150–600 Hz: {f0:.0f} Hz, {prom:.1f} dB above the ±200 Hz baseline"
              + ("" if prom >= LINE_DB else f" (below the {LINE_DB:g} dB mark, not drawn)"))
    if "ecg" in rs:
        e = rs["ecg"]
        print(f"ECG noise, {rs.get('ecg_step', '?')}: R-peak {e['r_peak_uv']:.0f} µV, {e['baseline_rms_uv']:.0f} µV RMS in the "
              f"T-to-P stretch (per-beat detrended), {e['n_peaks']} peaks in 5 s")
    for n, tot, bad, pct in rs.get("rr", []):
        print(f"RR glitches {n:<12} {bad:>4}/{tot:<5} {pct:5.1f} %")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
