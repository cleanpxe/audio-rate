#!/usr/bin/env python3
"""plot_assignment1.py — paired audio-spectrogram + ECG figures from one session bundle.

Usage: python3 eval/plot_assignment1.py <bundle_dir> [--event stage_2_start] [--offset-s 60]
                                        [--duration-s 20] [--fmax 4000] [--out DIR] [--no-overview]

Figure 1 (pair):      audio spectrogram in dBFS over the chosen window, the H10 ECG in µV on the
                      same host-time axis, and instantaneous HR from the RR intervals under it
                      (HR axis set by beats within 20 % of their local median, ±7 beats; off-scale beats drawn as markers).
                      The window starts at the chosen event + offset (default: 60 s into stage 2),
                      or at --start-s seconds into the recording when there is no event.
Figure 2 (overview):  whole-session audio level (RMS per second, dBFS) and HR (bpm) with the
                      runbook events marked, so the window of figure 1 can be placed in context.

Clocks: WAV sample i is at anchor.host_time_ns + i / rate (as in check_clap.py). ECG Polar
timestamps are mapped to host time with the arrival-minus-Polar line fitted by check_strap.drift,
so BLE arrival jitter never sets ECG timing. RR intervals are stamped at packet arrival.

Output: PNG files in --out (default ./figures/<bundle_name>/), titled with the participant CODE
taken from the bundle folder name only. Derived figures only — the WAV never leaves the bundle.
Needs numpy and matplotlib; reads the bundle, never writes into it.
"""
import argparse
import json
import math
import struct
import sys
import wave
from pathlib import Path

try:
    import numpy as np
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except ModuleNotFoundError as e:  # the other eval scripts are stdlib-only; this one plots
    sys.exit(f"{e.name} is not installed — run: python3 -m pip install numpy matplotlib")

try:
    from eval.check_capture import read_events_effective, read_strap_stream, startup_trim
    from eval.check_strap import drift
except ModuleNotFoundError:  # run as a script (python3 eval/plot_assignment1.py …)
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.check_capture import read_events_effective, read_strap_stream, startup_trim
    from eval.check_strap import drift

FULL_SCALE = 32768.0
FLOOR_DB = -120.0
FONT = 12
STAGE_LABELS = ("rest_start", "ref_start", "practice_start", "warmup_start", "stage_1_start", "stage_2_start",
                "stage_3_start", "stage_4_start", "recovery1_start", "bout_start", "recovery2_start", "session_end")


def db(x):
    return 20.0 * np.log10(np.maximum(np.asarray(x, dtype=np.float64), 10 ** (FLOOR_DB / 20)))


class Bundle:
    def __init__(self, path: Path):
        self.path = path
        self.code = path.name.split("_")[0]          # P01 / TEST — never anything else from the folder
        self.md = json.loads((path / "metadata.json").read_text())
        anchor = self.md.get("audio_anchor")
        if not anchor:
            sys.exit("metadata.json has no audio_anchor — the bundle predates the clock anchor")
        self.anchor_ns = int(anchor["host_time_ns"])
        self.wav = path / ((self.md.get("audio") or {}).get("file") or "audio_A.wav")
        with wave.open(str(self.wav), "rb") as w:
            self.rate, self.frames, self.width = w.getframerate(), w.getnframes(), w.getsampwidth()
        if self.width != 2:
            sys.exit(f"{self.wav.name}: expected 16-bit samples, got {8 * self.width}-bit")
        self.events = read_events_effective(path) if (path / "events.csv").exists() else []
        self.ecg = self._ecg_host()
        self.hr = self._hr_from_rr()

    # --- clocks ---------------------------------------------------------------------------
    def sample_at(self, host_ns):
        return int(round((host_ns - self.anchor_ns) / 1e9 * self.rate))

    def host_at(self, sample):
        return self.anchor_ns + int(round(sample / self.rate * 1e9))

    def event(self, label):
        hits = [t for t, l, _ in self.events if l == label]
        return hits[-1] if hits else None

    # --- streams --------------------------------------------------------------------------
    def read_audio(self, start_sample, n):
        start = max(0, start_sample)
        n = max(0, min(n, self.frames - start))
        with wave.open(str(self.wav), "rb") as w:
            w.setpos(start)
            raw = w.readframes(n)
        return start, np.frombuffer(raw, dtype="<i2").astype(np.float64) / FULL_SCALE

    def rms_per_second(self):
        """Whole-file RMS per second in dBFS, read in chunks so a 47-min WAV never sits in memory as floats."""
        out = []
        with wave.open(str(self.wav), "rb") as w:
            while True:
                raw = w.readframes(self.rate)
                if not raw:
                    break
                x = np.frombuffer(raw, dtype="<i2").astype(np.float64) / FULL_SCALE
                out.append(math.sqrt(float(np.mean(x * x))) if len(x) else 0.0)
        return np.arange(len(out)) + 0.5, db(out)

    def _ecg_host(self):
        f = self.path / "h10_ecg.csv"
        if not f.exists():
            return None
        rows = read_strap_stream(f)
        rows = rows[startup_trim(rows)[0]:]
        if not rows:
            return None
        d = drift(self.path, "h10_ecg.csv")
        polar = np.array([p for _, p, _ in rows], dtype=np.float64)
        uv = np.array([v[0] for _, _, v in rows], dtype=np.float64)
        if "intercept_ms" in d:   # arrival = polar + a + b·x  (x in s from the first packet)
            x = (polar - d["x0_polar_ns"]) / 1e9
            host = polar + (d["intercept_ms"] + d["slope_ppm"] / 1e3 * x) * 1e6
            how = f"Polar clock, drift-corrected ({d['slope_ppm']:+.0f} ppm)"
        else:
            host = np.array([a for a, _, _ in rows], dtype=np.float64)
            how = "BLE arrival time (too few packets for a drift fit)"
        span = (polar[-1] - polar[0]) / 1e9
        hz = (len(polar) - 1) / span if span > 0 else float("nan")
        return {"host_ns": host, "uv": uv, "hz": hz, "how": how}

    def _hr_from_rr(self):
        f = self.path / "h10_rr.csv"
        if not f.exists():
            return None
        import csv
        t, hr = [], []
        with f.open(newline="") as fh:
            for row in csv.DictReader(fh):
                if row.get("rr_ms"):
                    t.append(int(row["arrival_host_ns"])); hr.append(60000.0 / float(row["rr_ms"]))
                elif row.get("hr"):
                    t.append(int(row["arrival_host_ns"])); hr.append(float(row["hr"]))
        return {"host_ns": np.array(t, dtype=np.float64), "bpm": np.array(hr)} if t else None


# --- spectrogram -----------------------------------------------------------------------------
def spectrogram_dbfs(x, rate, nfft=2048, hop=None):
    """Hann STFT; magnitude scaled so a full-scale sine reads 0 dBFS in its bin. Returns (t_s, f_hz, S_db)."""
    hop = hop or max(1, rate // 100)                      # 10 ms columns
    if len(x) < nfft:
        x = np.pad(x, (0, nfft - len(x)))
    win = np.hanning(nfft)
    n_frames = 1 + (len(x) - nfft) // hop
    idx = np.arange(nfft)[None, :] + hop * np.arange(n_frames)[:, None]
    frames = x[idx] * win
    mag = np.abs(np.fft.rfft(frames, axis=1)) * (2.0 / win.sum())
    t = (np.arange(n_frames) * hop + nfft / 2) / rate
    f = np.fft.rfftfreq(nfft, 1.0 / rate)
    return t, f, db(mag).T


# --- figures ---------------------------------------------------------------------------------
def figure_pair(b: Bundle, t0_ns, duration_s, fmax, title_tag):
    s0 = b.sample_at(t0_ns)
    start, x = b.read_audio(s0, int(duration_s * b.rate))
    if len(x) == 0:
        sys.exit("the requested window lies outside the recording")
    w0_ns = b.host_at(start)
    T = len(x) / b.rate
    t, f, S = spectrogram_dbfs(x, b.rate)
    keep = f <= fmax

    rows = 2 + (1 if b.hr is not None else 0)
    fig, axes = plt.subplots(rows, 1, figsize=(11, 3.2 * rows), sharex=True,
                             gridspec_kw={"height_ratios": [2.2, 1.2] + ([0.9] if rows == 3 else [])})
    ax = axes[0]
    vmax = float(np.percentile(S[keep], 99.5))
    im = ax.pcolormesh(t, f[keep] / 1000.0, S[keep], shading="auto", cmap="magma", vmin=vmax - 70, vmax=vmax)
    ax.set_ylabel("Frequency (kHz)")
    ax.set_title(f"{b.code} — {title_tag} · audio {b.rate / 1000:g} kHz, Hann 2048, 10 ms hop")
    cb = fig.colorbar(im, ax=ax, pad=0.01)
    cb.set_label("Level (dBFS)")

    ax = axes[1]
    if b.ecg is not None:
        m = (b.ecg["host_ns"] >= w0_ns) & (b.ecg["host_ns"] <= w0_ns + T * 1e9)
        te = (b.ecg["host_ns"][m] - w0_ns) / 1e9
        ax.plot(te, b.ecg["uv"][m], lw=0.8, color="#1f4e79")
        ax.set_title(f"Polar H10 ECG · {b.ecg['hz']:.0f} Hz · {b.ecg['how']}", fontsize=FONT)
        if m.sum() == 0:
            ax.text(0.5, 0.5, "no ECG samples in this window", ha="center", transform=ax.transAxes)
    else:
        ax.text(0.5, 0.5, "no h10_ecg.csv in the bundle", ha="center", transform=ax.transAxes)
    ax.set_ylabel("ECG (µV)")
    ax.grid(alpha=0.3)

    if rows == 3:
        ax = axes[2]
        m = (b.hr["host_ns"] >= w0_ns - 2e9) & (b.hr["host_ns"] <= w0_ns + (T + 2) * 1e9)
        th, bpm = (b.hr["host_ns"][m] - w0_ns) / 1e9, b.hr["bpm"][m]
        ax.step(th, bpm, where="post", color="#b03a2e")
        clip_hr_axis(ax, th, bpm)
        ax.set_ylabel("HR from RR (bpm)")
        ax.grid(alpha=0.3)

    axes[-1].set_xlabel("Time in window (s)")
    axes[-1].set_xlim(0, T)
    for a in axes:
        a.tick_params(labelsize=FONT)
    fig.tight_layout()
    return fig


def local_median(x, half=7):
    """Median of each beat's neighbourhood (±half beats, edges padded by reflection)."""
    if len(x) <= 2 * half:
        return np.full(len(x), float(np.median(x)))
    p = np.pad(np.asarray(x, dtype=float), half, mode="reflect")
    return np.median(np.lib.stride_tricks.sliding_window_view(p, 2 * half + 1), axis=1)


def clip_hr_axis(ax, t, bpm, tol=0.2, pad_bpm=3.0):
    """Set the HR axis from the beats within ±tol of their LOCAL median (±7 neighbouring beats; the design
    note's artefact rule), so one missed or doubled beat doesn't squash the trace, while real HR change over
    a whole session (rest 60 → stage 2 175) stays on scale. Off-scale beats are drawn as markers at the
    edge and counted, so nothing is hidden."""
    if len(bpm) < 4:
        return
    keep = np.abs(bpm - local_median(bpm)) <= tol * local_median(bpm)
    if keep.sum() < 2:
        return
    lo, hi = float(bpm[keep].min()) - pad_bpm, float(bpm[keep].max()) + pad_bpm
    ax.set_ylim(lo, hi)
    out = ~keep
    if out.any():
        ax.plot(t[out], np.clip(bpm[out], lo, hi), "v", color="#b03a2e", ms=6, clip_on=False)
        ax.text(0.995, 0.04, f"{int(out.sum())} beat{'s' if out.sum() != 1 else ''} off-scale (>{tol:.0%} off the local median) ▾",
                ha="right", va="bottom", transform=ax.transAxes, fontsize=FONT - 2, color="#b03a2e")


def figure_overview(b: Bundle):
    t_s, level = b.rms_per_second()
    rows = 1 + (1 if b.hr is not None else 0)
    fig, axes = plt.subplots(rows, 1, figsize=(12, 3.0 * rows + 0.8), sharex=True)
    axes = np.atleast_1d(axes)
    ax = axes[0]
    ax.plot(t_s / 60.0, level, lw=0.8, color="#333333")
    ax.set_ylabel("Audio level, RMS per 1 s (dBFS)")
    ax.set_title(f"{b.code} — whole session · audio {b.rate / 1000:g} kHz · {b.frames / b.rate / 60:.1f} min")
    ax.grid(alpha=0.3)
    if rows == 2:
        ax = axes[1]
        th = (b.hr["host_ns"] - b.anchor_ns) / 1e9 / 60.0
        ax.plot(th, b.hr["bpm"], lw=0.8, color="#b03a2e")
        clip_hr_axis(ax, th, b.hr["bpm"])
        ax.set_ylabel("HR from RR (bpm)")
        ax.grid(alpha=0.3)
    for t, label, _ in b.events:
        if label in STAGE_LABELS:
            xm = (t - b.anchor_ns) / 1e9 / 60.0
            for a in axes:
                a.axvline(xm, color="#888888", lw=0.8, ls="--")
            axes[0].text(xm, axes[0].get_ylim()[1], label.replace("_start", ""), rotation=90, va="top", ha="right",
                         fontsize=FONT - 2, color="#555555")
    axes[-1].set_xlabel("Session time (min)")
    axes[-1].set_xlim(0, b.frames / b.rate / 60.0)
    for a in axes:
        a.tick_params(labelsize=FONT)
    fig.tight_layout()
    return fig


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle")
    p.add_argument("--event", default="stage_2_start", help="runbook event the window is measured from")
    p.add_argument("--offset-s", type=float, default=60.0, help="seconds after the event")
    p.add_argument("--start-s", type=float, default=None, help="absolute start (s into the recording); overrides --event")
    p.add_argument("--duration-s", type=float, default=20.0)
    p.add_argument("--fmax", type=float, default=4000.0, help="top of the spectrogram, Hz")
    p.add_argument("--out", default=None, help="output folder (default ./figures/<bundle_name>/)")
    p.add_argument("--no-overview", action="store_true")
    p.add_argument("--dpi", type=int, default=150)
    a = p.parse_args(argv)
    plt.rcParams.update({"font.size": FONT, "axes.titlesize": FONT + 1, "axes.labelsize": FONT})

    b = Bundle(Path(a.bundle).expanduser().resolve())
    out = Path(a.out) if a.out else Path("figures") / b.path.name
    out.mkdir(parents=True, exist_ok=True)

    if a.start_s is not None:
        t0, tag, stem = b.host_at(int(a.start_s * b.rate)), f"{a.start_s:g} s into the recording", f"pair_{a.start_s:g}s"
    else:
        ev = b.event(a.event)
        if ev is None:
            have = sorted({l for _, l, _ in b.events})
            sys.exit(f"no '{a.event}' event in events.csv (have: {', '.join(have) or 'none'}); use --event or --start-s")
        t0 = ev + int(a.offset_s * 1e9)
        tag, stem = f"{a.event} +{a.offset_s:g} s, {a.duration_s:g} s window", f"pair_{a.event}_{a.offset_s:g}s"
    fig = figure_pair(b, t0, a.duration_s, a.fmax, tag)
    f1 = out / f"{stem}.png"
    fig.savefig(f1, dpi=a.dpi); plt.close(fig)
    print(f"wrote {f1}")
    if not a.no_overview:
        fig = figure_overview(b)
        f2 = out / "session_overview.png"
        fig.savefig(f2, dpi=a.dpi); plt.close(fig)
        print(f"wrote {f2}")
    ecg = f"ECG {b.ecg['hz']:.0f} Hz ({b.ecg['how']})" if b.ecg else "no ECG"
    print(f"caption facts: {b.code} · audio {b.rate} Hz 16-bit mono, {b.frames / b.rate:.0f} s · {ecg} · "
          f"events {len(b.events)} · figures carry the participant code only")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
