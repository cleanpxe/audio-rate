#!/usr/bin/env python3
"""check_qualification.py — Phase 0 acceptance tests 3 and 4 on a session bundle.

Usage: python3 eval/check_qualification.py <bundle_dir> [--reference eval/reference.json] [--tol-db 1.0]

Locates the reference playback from the tone-1 onset near the `ref_start` event (events.csv; the tap is
only a hint, `--no-align` trusts it) and the audio anchor, then:
  test 3  the three 1 kHz tones (-20/-30/-40 dBFS at the source) are recorded 10 ± tol dB apart
          and monotonic — a compressed spacing means AGC is still active;
  test 4  the floor between pink-noise bursts is not digital silence (no gating) and the burst's
          1–4 kHz band is not missing relative to 200–1000 Hz (no noise-suppression hole);
  room tone  RMS dBFS and the 1–4 kHz / 200–1 kHz band ratio are recorded.
A test is INCONCLUSIVE (exit 2), not FAIL, when its signal is < 20 dB above the floor it is judged against
(a tone vs the room's 1 kHz level; a pink burst vs the gap after it in the 200–4000 Hz band), or when a tone's
level is not steady across its 1 s slices (spread > 2 dB: the mic or the source moved, or the mic is worn — a
DSP compresses steadily, a moving head wobbles; E1002-1 / E1007-1). Qualify with a still mic.
Neither test is judged — NO REFERENCE, exit 3 — when no reference was heard: no 1 kHz onset near the tap, or
tone 1 is not a tone (its 1 kHz level < 20 dB above the 975–1025 Hz neighbours; a played tone stands ~90 dB above
the room there, 09-29). Judging silence or room noise as if it were the reference gave "raise the Mac volume"
on P03 and a "spectral hole" FAIL on E1014-2 (both 10-14, nothing played).
Writes the outcome into <bundle>/qa.json under "qualification". Stdlib only.
"""
import argparse, cmath, csv, json, math, struct, sys, wave
from pathlib import Path

MIN_MARGIN_DB = 20.0   # a tone must stand this far above the room's 1 kHz floor to be judged
STEADY_MAX_DB = 2.0    # a tone's 1 kHz level may vary this much across its 1 s slices and still be judged
STEADY_SLICE_S = 1.0
TONAL_MIN_DB = 20.0    # tone 1's 1 kHz level over its 975–1025 Hz neighbours: below this, no reference was heard

try:
    from eval.check_capture import read_events_effective
except ModuleNotFoundError:  # run as a script
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from eval.check_capture import read_events_effective

def read_wav(path):
    with wave.open(str(path), "rb") as w:
        rate, n = w.getframerate(), w.getnframes()
        return rate, struct.unpack("<%dh" % n, w.readframes(n))

def rms_dbfs(x):
    if not x: return None
    ms = sum(v * v for v in x) / len(x)
    return 20 * math.log10(math.sqrt(ms) / 32768) if ms > 0 else None

def goertzel_dbfs(x, rate, hz):
    """RMS dBFS of the sinusoid at `hz` inside x (Goertzel, nearest exact bin)."""
    n = len(x); k = int(round(hz * n / rate)); w = 2 * math.pi * k / n; c = 2 * math.cos(w)
    s1 = s2 = 0.0
    for v in x:
        s0 = v + c * s1 - s2; s2 = s1; s1 = s0
    power = s1 * s1 + s2 * s2 - c * s1 * s2
    peak = 2 * math.sqrt(max(power, 0)) / n
    return 20 * math.log10(peak / math.sqrt(2) / 32768) if peak > 0 else -200.0

NEIGHBOUR_OFFSETS_HZ = (-25, -20, -15, -10, -5, 5, 10, 15, 20, 25)


def narrowband_floor(x, rate, hz):
    """The room's level at `hz`, as the Goertzel measures a tone: the larger of the centre bin and the mean
    power of ten neighbours (975–1025 Hz for 1 kHz). A single 0.125 Hz bin of noise is a random draw
    (−116 to −148 dBFS in the 11:27 room); the neighbours steady it, the centre still catches a real hum."""
    centre = goertzel_dbfs(x, rate, hz)
    pw = [10 ** (goertzel_dbfs(x, rate, hz + d) / 10) for d in NEIGHBOUR_OFFSETS_HZ]
    neighbours = 10 * math.log10(sum(pw) / len(pw)) if sum(pw) > 0 else -200.0
    return {"centre_dbfs": centre, "neighbours_dbfs": neighbours, "floor_dbfs": max(centre, neighbours)}


def inband_db(x, rate, lo=200, hi=4000):
    """Power in the breath band (hum below 200 Hz excluded), dB of arbitrary but comparable units."""
    bp = band_powers(x, rate)
    p = bp["b200_1000"] + bp["b1000_4000"]
    return 10 * math.log10(p) if p > 0 else None


def _fft(a):
    n = len(a)
    if n == 1: return a
    even = _fft(a[0::2]); odd = _fft(a[1::2])
    out = [0j] * n
    for k in range(n // 2):
        t = cmath.exp(-2j * math.pi * k / n) * odd[k]
        out[k] = even[k] + t; out[k + n // 2] = even[k] - t
    return out

def band_powers(x, rate, n=4096):
    """Hann-windowed averaged power in the 200–1000 and 1000–4000 Hz bands (arbitrary units, comparable)."""
    n = min(n, 1 << (max(len(x), 2).bit_length() - 1))
    hops = max(1, (len(x) - n) // n)
    acc = [0.0] * (n // 2 + 1)
    for h in range(hops):
        seg = x[h * n:h * n + n]
        win = [seg[i] * (0.5 - 0.5 * math.cos(2 * math.pi * i / n)) for i in range(n)]
        spec = _fft([complex(v, 0) for v in win])
        for k in range(n // 2 + 1): acc[k] += abs(spec[k]) ** 2
    def band(lo, hi):   # mean power per hop, so windows of different length compare
        return sum(acc[k] for k in range(n // 2 + 1) if lo <= k * rate / n < hi) / hops
    return {"b200_1000": band(200, 1000), "b1000_4000": band(1000, 4000), "n": n, "hops": hops}

def read_events(bundle):
    """Effective events (undo applied)."""
    return read_events_effective(bundle)

def find_tone_onset(x, rate, around, hz=1000.0, search_s=15.0, win_s=0.05, hold_s=1.0):
    """First 50 ms window within ±search_s of `around` whose `hz` level is within 6 dB of the loudest
    such window (tone 1 is the loudest segment) AND stays there for `hold_s` — tone 1 lasts 10 s, so a
    brief blip before playback (11:43 run: a restarted afplay or a click at 1.5 s) is not the onset.
    None when no tone stands above -70 dBFS."""
    w = max(1, int(win_s * rate))
    lo = max(0, around - int(search_s * rate)); hi = min(len(x) - w, around + int(search_s * rate))
    levels = [(goertzel_dbfs(x[i:i + w], rate, hz), i) for i in range(lo, max(lo, hi), w)]
    if not levels: return None
    peak = max(l for l, _ in levels)
    if peak < -70: return None
    hold = max(1, int(round(hold_s / win_s)))
    ok = [l >= peak - 6 for l, _ in levels]
    for j in range(len(levels) - hold + 1):
        if all(ok[j:j + hold]):
            return levels[j][1]
    return None

def segments_in_bundle(bundle, ref_json, x=None, rate=None, align=True):
    """Segment sample ranges. The `ref_start` tap is only a hint: a person never taps at the exact moment
    playback starts (E0929 run: 5.65 s early). With align=True the playback start is taken from the tone-1
    onset near the tap; the tap offset is reported."""
    md = json.loads((bundle / "metadata.json").read_text()); anchor = md["audio_anchor"]
    ref = json.loads(Path(ref_json).read_text())
    starts = [t for t, l, _ in read_events(bundle) if l == "ref_start"]
    if not starts: raise ValueError("no ref_start event in events.csv")
    arate = anchor["sample_rate"]
    tap = int(round((starts[0] - anchor["host_time_ns"]) / 1e9 * arate))     # WAV sample of the tap
    lead = next(s["end_s"] for s in ref["segments"] if s["label"] == "lead_in")
    s0, alignment = tap, {"method": "tap", "tap_offset_s": None, "note": "tap used as playback start"}
    if align and x is not None:
        onset = find_tone_onset(x, rate, tap + int(lead * rate), hz=ref["tone_hz"])
        if onset is None:
            alignment["note"] = "no 1 kHz onset found within ±15 s of the tap; tap used as playback start"
        else:
            s0 = onset - int(round(lead * rate))
            alignment = {"method": "tone_1_onset", "tap_offset_s": (tap - s0) / rate,
                         "note": "playback start from the tone-1 onset; tap_offset_s > 0 means the tap came after playback started"}
    segs = {seg["label"]: (int(round(s0 + seg["start_s"] * arate)), int(round(s0 + seg["end_s"] * arate)), seg) for seg in ref["segments"]}
    return segs, ref, alignment

def tone_stability_db(x, rate, hz, slice_s=STEADY_SLICE_S):
    """Spread (max − min, dB) of the `hz` level across consecutive `slice_s` slices of a tone segment."""
    w = max(1, int(slice_s * rate))
    levels = [goertzel_dbfs(x[i:i + w], rate, hz) for i in range(0, len(x) - w + 1, w)]
    return (max(levels) - min(levels)) if len(levels) > 1 else 0.0

def qualify(bundle: Path, ref_json, tol_db=1.0, align=True):
    md = json.loads((bundle / "metadata.json").read_text())
    rate, x = read_wav(bundle / md["audio"]["file"])
    segs, ref, alignment = segments_in_bundle(bundle, ref_json, x, rate, align)
    def mid(a, b, trim_s=1.0):
        t = int(trim_s * rate); a, b = max(0, a + t), min(len(x), b - t); return list(x[a:b])
    # Was a reference heard at all? Silence or room noise must not be judged as if it were the reference.
    t1a, t1b, _ = segs["tone_1"]
    t1 = narrowband_floor(mid(t1a, t1b), rate, ref["tone_hz"])
    tonality = t1["centre_dbfs"] - t1["neighbours_dbfs"]
    onset_missing = align and alignment["method"] == "tap"
    reference_check = {"found": not onset_missing and tonality >= TONAL_MIN_DB, "onset_found": not onset_missing,
                       "tonality_db": tonality, "min_tonality_db": TONAL_MIN_DB}
    if not reference_check["found"]:
        why = ("no 1 kHz onset within ±15 s of the ref_start tap" if onset_missing else
               f"tone 1 is only {tonality:.1f} dB above its 975–1025 Hz neighbours (a played tone stands far above {TONAL_MIN_DB:g})")
        nr = {"status": "no_reference", "pass": False,
              "problems": [f"no reference heard: {why}. It was not played, was too quiet, or the tap is far from playback; "
                           "play it again through the external speaker with the mic still, and tap ref_start as it starts"]}
        return {"reference": str(ref_json), "rate": rate, "ref_start_sample": segs["lead_in"][0], "alignment": alignment,
                "reference_check": reference_check, "test3": dict(nr), "test4": dict(nr), "room_tone": None, "pass": False}
    tones = [segs[f"tone_{i}"] for i in (1, 2, 3)]
    levels = [goertzel_dbfs(mid(a, b), rate, ref["tone_hz"]) for a, b, _ in tones]
    source = [s["level_dbfs"] for _, _, s in tones]
    steps = [levels[0] - levels[1], levels[1] - levels[2]]
    expected = [source[0] - source[1], source[1] - source[2]]
    t3_problems = [f"step {i + 1}: {st:.1f} dB recorded vs {ex:.0f} dB at the source" for i, (st, ex) in enumerate(zip(steps, expected)) if abs(st - ex) > tol_db]
    if not (levels[0] > levels[1] > levels[2]): t3_problems.append("levels not monotonic")
    # Each tone must clear the room's own level AT 1 kHz (same Goertzel, same window length on the room tone);
    # otherwise the step measures noise, not the chain, and the verdict is "too quiet to judge".
    ra, rb, _ = segs["room_tone"]
    nb = narrowband_floor(mid(ra, rb), rate, ref["tone_hz"])
    floor_1k = nb["floor_dbfs"]
    margins = [l - floor_1k for l in levels]
    quiet = [i + 1 for i, m in enumerate(margins) if m < MIN_MARGIN_DB]
    # A step can only be read when each tone is steady for its whole 10 s: a DSP compresses steadily, a worn or
    # moving mic (or a moved speaker) wobbles the level and the step measures geometry, not the chain.
    stability = [tone_stability_db(mid(a, b), rate, ref["tone_hz"]) for a, b, _ in tones]
    unsteady = [i + 1 for i, sp in enumerate(stability) if sp > STEADY_MAX_DB]
    if quiet or unsteady:
        status = "inconclusive"
        t3_problems = [f"tone {i} only {margins[i - 1]:.1f} dB above the 1 kHz room floor ({floor_1k:.1f} dBFS) — too quiet to judge; "
                       f"raise the Mac volume until every tone clears it by {MIN_MARGIN_DB:g} dB" for i in quiet]
        t3_problems += [f"tone {i} level not steady: {stability[i - 1]:.1f} dB spread across its 1 s slices (max {STEADY_MAX_DB:g}) — "
                        f"the mic or the source moved, or the mic is worn; qualify with a still mic on a stand" for i in unsteady]
    else:
        status = "fail" if t3_problems else "pass"
    test3 = {"levels_dbfs": levels, "steps_db": steps, "expected_steps_db": expected, "tol_db": tol_db,
             "floor_1k_dbfs": floor_1k, "floor_1k_detail": nb, "margin_db": margins, "stability_db": stability,
             "status": status, "problems": t3_problems, "pass": status == "pass"}
    problems = []; quiet4 = []; bursts = []; floors = []; margins4 = []
    expected_db = 10 * math.log10(math.log(4000 / 1000) / math.log(1000 / 200))   # pink noise: energy ∝ ln(f2/f1) → -0.65 dB
    for i in (1, 2, 3):
        a, b, _ = segs[f"pink_{i}"]; ga, gb, _ = segs[f"pink_gap_{i}"]
        burst = mid(a, b, 0.5); gap = mid(ga, gb, 0.5)
        bl = rms_dbfs(burst); fl = rms_dbfs(gap)
        bursts.append(bl); floors.append(fl)
        # Burst vs gap is judged in the 200–4000 Hz breath band: a room hum below 200 Hz (11:27 run, −56 dBFS
        # broadband) must not decide it. Digital silence in the gap is still judged broadband: it means gating.
        bi, gi = inband_db(burst, rate), inband_db(gap, rate)
        m = (bi - gi) if bi is not None and gi is not None else None
        margins4.append(m)
        if fl is None: problems.append(f"gating: floor after burst {i} is digital silence")
        elif m is not None and m < MIN_MARGIN_DB:
            quiet4.append(f"burst {i} only {m:.1f} dB above the gap after it in 200–4000 Hz — too quiet to judge (or a sound in that gap)")
        bp = band_powers(burst, rate)
        if bp["b200_1000"] > 0:
            ratio_db = 10 * math.log10(bp["b1000_4000"] / bp["b200_1000"]) if bp["b1000_4000"] > 0 else -99.0
            if ratio_db < expected_db - 12: problems.append(f"spectral hole: burst {i} 1–4 kHz is {expected_db - ratio_db:.1f} dB below pink")
    status4 = "fail" if problems else ("inconclusive" if quiet4 else "pass")
    test4 = {"burst_dbfs": bursts, "floor_dbfs": floors, "margin_db": margins4, "status": status4, "problems": problems + quiet4, "pass": status4 == "pass"}
    ra, rb, _ = segs["room_tone"]; room = mid(ra, rb, 1.0)
    bp = band_powers(room, rate)
    room_tone = {"rms_dbfs": rms_dbfs(room),
                 "band_ratio_1_4k_over_200_1k_db": (10 * math.log10(bp["b1000_4000"] / bp["b200_1000"]) if bp["b200_1000"] > 0 and bp["b1000_4000"] > 0 else None)}
    return {"reference": str(ref_json), "rate": rate, "ref_start_sample": segs["lead_in"][0], "alignment": alignment, "reference_check": reference_check,
            "test3": test3, "test4": test4, "room_tone": room_tone, "pass": test3["pass"] and test4["pass"]}

def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle"); p.add_argument("--reference", default=str(Path(__file__).resolve().parent / "reference.json")); p.add_argument("--tol-db", type=float, default=1.0)
    p.add_argument("--no-align", action="store_true", help="trust the ref_start tap instead of locating the tone-1 onset")
    a = p.parse_args(argv)
    b = Path(a.bundle).expanduser().resolve()
    r = qualify(b, a.reference, a.tol_db, align=not a.no_align)
    al = r["alignment"]
    print(f"info  alignment                  {al['method']}" + (f"; tap was {al['tap_offset_s']:+.2f} s from playback start" if al["tap_offset_s"] is not None else f"; {al['note']}"))
    t3, t4 = r["test3"], r["test4"]
    if t3["status"] == "no_reference":
        print(f"NO REFERENCE  tests 3 and 4 not judged — {t3['problems'][0]}")
    else:
        print(f"{t3['status'].upper():<4}  test 3 cal-tone linearity   levels {', '.join(f'{l:.1f}' for l in t3['levels_dbfs'])} dBFS; steps {t3['steps_db'][0]:.1f} / {t3['steps_db'][1]:.1f} dB (±{a.tol_db:g})" + (("; " + "; ".join(t3["problems"])) if t3["problems"] else ""))
        print(f"{t4['status'].upper():<4}  test 4 pink-noise gating    bursts {', '.join(f'{v:.1f}' if v is not None else 'silent' for v in t4['burst_dbfs'])} dBFS; floors {', '.join(f'{v:.1f}' if v is not None else 'DIGITAL SILENCE' for v in t4['floor_dbfs'])}" + (("; " + "; ".join(t4["problems"])) if t4["problems"] else ""))
        rt = r["room_tone"]["rms_dbfs"]
        print(f"info  room tone                  {'digital silence' if rt is None else f'{rt:.1f} dBFS'}")
    qa_path = b / "qa.json"
    qa = json.loads(qa_path.read_text()) if qa_path.exists() else {}
    qa["qualification"] = r
    qa_path.write_text(json.dumps(qa, indent=2, sort_keys=True) + "\n")
    states = {t3["status"], t4["status"]}
    verdict = ("NO REFERENCE" if "no_reference" in states else
               "FAIL" if "fail" in states else ("INCONCLUSIVE" if "inconclusive" in states else "PASS"))
    print("\nQUALIFICATION " + verdict + f" → {qa_path.name}")
    return {"PASS": 0, "FAIL": 1, "INCONCLUSIVE": 2, "NO REFERENCE": 3}[verdict]

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
