"""Six hand features using only samples inside the supplied audio window."""

from dataclasses import dataclass

import numpy as np
from scipy.signal import welch


FEATURE_NAMES = ("breaths_per_min", "level_dbfs", "modulation_db", "centroid_hz",
                 "crest_db", "high_band_dbfs")


def extract_window(pcm, rate):
    """Compute candidate features from a 10 s native-rate PCM16 window."""
    if rate not in (16000, 48000) or pcm.shape != (10 * rate,):
        raise ValueError("expected 10 seconds of mono PCM16 at 16 or 48 kHz")
    x = pcm.astype(np.float64) / 32768
    # A fixed within-frame band selection, with no samples after window end.
    frames = x.reshape(200, -1)
    freq = np.fft.rfftfreq(frames.shape[1], 1 / rate)
    spectra = np.fft.rfft(frames)
    spectra[:, (freq < 300) | (freq > 3000)] = 0
    breath_band = np.fft.irfft(spectra, n=frames.shape[1])
    power = np.mean(breath_band ** 2, axis=1)
    level = 10 * np.log10(np.maximum(power, 1e-12))
    envelope = level - level.mean()
    corr = np.correlate(envelope, envelope, mode="full")[len(envelope) - 1:]
    rate_bpm = np.nan
    if corr[0] > 1e-9:
        peaks = [i for i in range(20, 151)
                 if corr[i] > 0 and corr[i] > corr[i - 1] and corr[i] >= corr[i + 1]]
        if peaks:
            strongest = max(corr[i] for i in peaks)
            rate_bpm = 1200 / next(i for i in peaks if corr[i] >= 0.85 * strongest)
    f, psd = welch(x, fs=rate, nperseg=1024)
    breath = (f >= 300) & (f <= 3000)
    high = (f >= 4000) & (f < 8000)
    breath_power = psd[breath].sum()
    centroid = (f[breath] @ psd[breath]) / breath_power if breath_power else np.nan
    rms = np.sqrt(power.mean())
    crest = 20 * np.log10(np.abs(breath_band).max() / rms) if rms else np.nan
    return np.array([
        rate_bpm,
        10 * np.log10(max(power.mean(), 1e-12)),
        np.percentile(level, 90) - np.percentile(level, 10),
        centroid,
        crest,
        10 * np.log10(max(psd[high].sum() * (f[1] - f[0]), 1e-12)),
    ])


@dataclass
class History:
    """Trailing summaries for one recording, reset after a long input gap."""

    horizons_s: tuple = (30, 120)
    reset_after_s: int = 15

    def __post_init__(self):
        self._rows = []

    def update(self, end_s, features):
        if self._rows:
            gap = end_s - self._rows[-1][0]
            if gap <= 0:
                raise ValueError("window ends must increase")
            if gap > self.reset_after_s:
                self._rows.clear()
        self._rows.append((end_s, features.copy()))
        self._rows = [(t, x) for t, x in self._rows if end_s - t < max(self.horizons_s)]
        values = [features]
        for horizon in self.horizons_s:
            recent = [(t, x) for t, x in self._rows if end_s - t < horizon]
            times = np.asarray([t for t, _ in recent], dtype=float)
            columns = np.array([x for _, x in recent]).T
            summary = np.full((3, len(features)), np.nan)
            for j, col in enumerate(columns):
                valid = np.isfinite(col)
                if valid.any():
                    summary[:2, j] = col[valid].mean(), col[valid].std()
                if valid.sum() > 1:
                    t = times[valid] - times[valid].mean()
                    summary[2, j] = (t @ col[valid]) / (t @ t)
            values.append(summary.ravel())
        return np.concatenate(values)
