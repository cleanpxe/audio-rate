#!/usr/bin/env python3
"""make_reference.py — generate the qualification reference: reference.wav + reference.json.

Usage: python3 eval/make_reference.py [--out eval] [--rate 48000] [--seed 1]

Timeline (66 s): 2 s silence · 1 kHz at -20 / -30 / -40 dBFS RMS (10 s each, 2 s gaps) ·
three 3 s pink-noise bursts at -30 dBFS with 3 s silences · 10 s silence (room tone).
Play it from a laptop speaker at the taped distance; the app marks `ref_start` when playback starts.
Stdlib only; deterministic for a given seed.
"""
import argparse, json, math, random, struct, sys, wave
from pathlib import Path

RATE_DEFAULT = 48000
TONE_HZ = 1000.0

def _build_timeline():
    t = 0.0; segs = []
    def add(label, kind, dur, level=None):
        nonlocal t
        segs.append({"label": label, "kind": kind, "start_s": round(t, 3), "end_s": round(t + dur, 3), "level_dbfs": level}); t += dur
    add("lead_in", "silence", 2)
    for i, lvl in enumerate((-20, -30, -40), 1):
        add(f"tone_{i}", "tone", 10, lvl); add(f"gap_{i}", "silence", 2)
    for i in range(1, 4):
        add(f"pink_{i}", "pink", 3, -30); add(f"pink_gap_{i}", "silence", 3)
    add("room_tone", "silence", 10)
    return segs

TIMELINE = _build_timeline()

def pink_noise(n, rng):
    """Paul Kellet's 1/f filter on white noise; normalised by the caller."""
    b0 = b1 = b2 = b3 = b4 = b5 = b6 = 0.0; out = []
    for _ in range(n):
        w = rng.uniform(-1, 1)
        b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759; b2 = 0.96900 * b2 + w * 0.1538520
        b3 = 0.86650 * b3 + w * 0.3104856; b4 = 0.55000 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.0168980
        out.append(b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362); b6 = w * 0.115926
    return out

def _scale_to_rms_dbfs(x, dbfs):
    target = 10 ** (dbfs / 20) * 32768
    rms = math.sqrt(sum(v * v for v in x) / len(x)) or 1.0
    return [v * target / rms for v in x]

def render(rate=RATE_DEFAULT, seed=1):
    rng = random.Random(seed); pcm = []
    for seg in TIMELINE:
        n = int(round((seg["end_s"] - seg["start_s"]) * rate))
        if seg["kind"] == "silence":
            pcm.extend([0] * n)
        elif seg["kind"] == "tone":
            amp = 10 ** (seg["level_dbfs"] / 20) * 32768 * math.sqrt(2)   # RMS → peak
            start = len(pcm)
            pcm.extend(int(round(amp * math.sin(2 * math.pi * TONE_HZ * (start + i) / rate))) for i in range(n))
        else:
            pcm.extend(int(round(v)) for v in _scale_to_rms_dbfs(pink_noise(n, rng), seg["level_dbfs"]))
    return [max(-32768, min(32767, v)) for v in pcm]

def write(out_dir: Path, rate=RATE_DEFAULT, seed=1):
    out_dir.mkdir(parents=True, exist_ok=True)
    wav_path, json_path = out_dir / "reference.wav", out_dir / "reference.json"
    pcm = render(rate, seed)
    with wave.open(str(wav_path), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate); w.writeframes(struct.pack("<%dh" % len(pcm), *pcm))
    json_path.write_text(json.dumps({"tone_hz": TONE_HZ, "rate": rate, "seed": seed, "duration_s": TIMELINE[-1]["end_s"], "segments": TIMELINE}, indent=2) + "\n")
    return wav_path, json_path

def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out", default="eval"); p.add_argument("--rate", type=int, default=RATE_DEFAULT); p.add_argument("--seed", type=int, default=1)
    a = p.parse_args(argv)
    wav_path, json_path = write(Path(a.out), a.rate, a.seed)
    print(f"wrote {wav_path} ({TIMELINE[-1]['end_s']:.0f} s at {a.rate} Hz) and {json_path}")
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
