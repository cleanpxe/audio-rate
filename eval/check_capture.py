#!/usr/bin/env python3
"""check_capture.py — Phase 0 acceptance checks on a session bundle.

Usage: python3 eval/check_capture.py <bundle_dir>

Opens metadata.json and the WAV it names, re-checks every hard-stop readback rule
(the same nine the app enforces, so the two cannot disagree silently), then, by schema:
  ≥ 1  the IMU file, rates, monotonicity, span and clock delta
  ≥ 2  the strap files, rates, monotonic Polar timestamps, logged settings, disconnects
  ≥ 3  events.csv (labels, order, span, an end mark), the session section, checksums.sha256
       (acceptance test 9) and Ray's ready.json handoff manifest
Prints one PASS/FAIL line per rule. Exit code 0 only if everything passes. Stdlib only.
Never reads participant identity: bundles are TEST_… or Pxx_….
"""
import csv
import hashlib
import json
import re
import sys
import wave
from pathlib import Path

ALLOWED_RATES = {16000, 44100, 48000}  # native rate to disk, resample offline (ADR 09-23; 44.1 kHz USB mics added 09-29)
ALLOWED_PORTS = {"MicrophoneBuiltIn", "MicrophoneWired", "USBAudio"}
REQUIRED_MODE = "AVAudioSessionModeMeasurement"
REQUIRED_CATEGORY = "AVAudioSessionCategoryRecord"
REQUIRED_MIC_MODE = "standard"
STUDY_INPUT_GAIN, INPUT_GAIN_TOL = 0.75, 0.01  # kept as the default; since 2026-10-14 the pin is per mic (MIC_GAINS)
# Mirrors MicGain.table in capture/AudioRateCore/Sources/AudioRateCore/MicGain.swift (a test reads that file):
# case-insensitive substring of route_port_name, first match wins, DEFAULT_GAIN otherwise.
MIC_GAINS = [("EarPods", 0.75), ("Razer Kraken", 0.75)]
DEFAULT_GAIN = 0.75


def study_gain(port_name: str) -> float:
    n = (port_name or "").lower()
    return next((g for m, g in MIC_GAINS if m.lower() in n), DEFAULT_GAIN)
FOLDER_RE = re.compile(r"^(TEST|P\d\d)_\d{4}-\d{2}-\d{2}(_\d{6})?$")
LABEL_RE = re.compile(r"^(recording_start|rest_start|ref_start|sync_start|undo|knock|clap|practice_start|warmup_start|stage_\d+_start|rpe_\d+|recovery1_start|bout_start|rpe_bout_\d+|recovery2_start|session_end|speech|note|aborted|pulse_count|rest_end)$")
MANIFEST_SCHEMA = "audiorate-handoff-1"


RAIL_MAGNITUDE = 32766            # = Int16Conversion.railMagnitude in the app: |sample| ≥ this is on the rails
RAIL_VALUES = (-32768, -32767, -32766, 32766, 32767)
RAIL_MAX_FRACTION = 1e-4          # a step fails when more than 0.01 % of its samples sit on the rails
RAIL_EXCUSE_S = 2.0               # ±2 s around a knock or clap mark: a deliberate impulse may touch full scale
RAIL_FREE_LABELS = {"knock", "clap", "speech", "note", "undo", "aborted", "recording_start", "session_end"}


# Rails are counted on raw little-endian bytes at C speed (array.count compared Python objects one by one:
# 46 s on a 48-min bundle). Low and high bytes are mapped to class codes; a sample is on the rails exactly
# when the two codes match, i.e. where their XOR is a zero byte.
#   high 0x7F with low 0xFE/0xFF → +32 766, +32 767        high 0x80 with low 0x00/0x01/0x02 → −32 768…−32 766
_RAIL_LOW = bytes(1 if b in (0xFE, 0xFF) else 2 if b in (0x00, 0x01, 0x02) else 0 for b in range(256))
_RAIL_HIGH = bytes(1 if b == 0x7F else 2 if b == 0x80 else 4 for b in range(256))


def _rails_in(data: bytes, lo: int, hi: int):
    """(samples on the rails, samples) in sample range [lo, hi) of 16-bit little-endian PCM bytes."""
    seg = data[2 * max(0, lo):2 * max(0, hi)]
    n = len(seg) // 2
    if n == 0: return 0, 0
    low, high = seg[0::2].translate(_RAIL_LOW), seg[1::2].translate(_RAIL_HIGH)
    x = int.from_bytes(low, "big") ^ int.from_bytes(high, "big")
    return x.to_bytes(n, "big").count(0), n


def audio_rails(path: Path, md: dict):
    """Samples on the rails, counted from the WAV itself (independent of metadata.clipped_samples).
    Returns (total, [(step, rails, samples)] with knock/clap windows excused, excused_count)."""
    wav = path / ((md.get("audio") or {}).get("file") or "audio_A.wav")
    with wave.open(str(wav), "rb") as w:
        rate, n = w.getframerate(), w.getnframes()
        data = w.readframes(n)                     # WAV PCM16 is little-endian on every platform
    total, _ = _rails_in(data, 0, n)
    anchor = md.get("audio_anchor") or {}
    events = []
    if (path / "events.csv").exists() and anchor:
        try: events = read_events_effective(path)
        except (ValueError, OSError): events = []
    def sample_of(t): return int(round((t - anchor["host_time_ns"]) / 1e9 * rate))
    marks = [(sample_of(t), l) for t, l, _ in events if l not in RAIL_FREE_LABELS and not l.startswith("rpe")]
    if not marks:
        r, m = _rails_in(data, 0, n)
        return total, [("recording", r, m)], 0
    end = next((sample_of(t) for t, l, _ in events if l in ("session_end", "aborted")), n)
    excuse = [(sample_of(t) - int(RAIL_EXCUSE_S * rate), sample_of(t) + int(RAIL_EXCUSE_S * rate)) for t, l, _ in events if l in ("knock", "clap")]
    steps, excused = [], 0
    for (a, label), (b, _) in zip(marks, marks[1:] + [(end, None)]):
        r, m = _rails_in(data, a, b)
        for ea, eb in excuse:
            lo, hi = max(a, ea), min(b, eb)
            if hi > lo:
                er, _ = _rails_in(data, lo, hi); r -= er; excused += er
        steps.append((label[:-6] if label.endswith("_start") else label, r, m))
    return total, steps, excused


def check_bundle(path: Path):
    """Return a list of (rule, passed, detail)."""
    results = []

    def add(rule, ok, detail=""):
        results.append((rule, bool(ok), detail))

    if not FOLDER_RE.match(path.name):
        add("folder_name", False, f"{path.name!r} is not TEST_/Pxx_ + date")
        return results
    add("folder_name", True, path.name)

    md_path = path / "metadata.json"
    try:
        md = json.loads(md_path.read_text())
        add("metadata_parses", True, str(md_path))
    except (OSError, json.JSONDecodeError) as e:
        add("metadata_parses", False, str(e))
        return results

    audio_name = (md.get("audio") or {}).get("file") or "audio_A.wav"
    wav_path = path / audio_name
    add("wav_exists", wav_path.exists(), str(wav_path))
    nframes = None
    rate = None
    if wav_path.exists():
        try:
            with wave.open(str(wav_path), "rb") as w:
                rate, ch, width, nframes = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
            add("wav_rate", rate in ALLOWED_RATES, f"{rate} Hz")
            add("wav_channels", ch == 1, f"{ch}")
            add("wav_sampwidth", width == 2, f"{width * 8} bit")
            add("wav_frames", nframes > 0, f"{nframes} frames = {nframes / rate:.2f} s" if rate else "")
        except wave.Error as e:
            add("wav_rate", False, f"not a WAV: {e}")

    add("schema_version", md.get("schema_version") in (0, 1, 2, 3), str(md.get("schema_version")))
    faults = md.get("faults") or []
    add("faults_empty", not faults, "; ".join(f.get("message", f.get("code", "?")) for f in faults))

    rb = md.get("readbacks") or {}
    srate, nrate = rb.get("session_sample_rate"), rb.get("input_node_sample_rate")
    add("rule_session_sample_rate", srate in ALLOWED_RATES, str(srate))
    add("rule_input_node_sample_rate", nrate in ALLOWED_RATES, str(nrate))
    add("rule_sample_rate_mismatch", srate == nrate, f"session {srate} vs input node {nrate}")
    if nframes is not None:
        add("wav_rate_matches_session", rate == srate, f"wav {rate} vs session {srate}")
    add("rule_route_port_type", rb.get("route_port_type") in ALLOWED_PORTS, f"{rb.get('route_port_type')} ({rb.get('route_port_name')})")
    add("rule_mode", rb.get("mode") == REQUIRED_MODE, str(rb.get("mode")))
    add("rule_category", rb.get("category") == REQUIRED_CATEGORY, str(rb.get("category")))
    add("rule_voice_processing", rb.get("voice_processing_enabled") is False, str(rb.get("voice_processing_enabled")))
    add("rule_echo_cancelled_input", rb.get("echo_cancelled_input_enabled") is False, str(rb.get("echo_cancelled_input_enabled")))
    add("rule_microphone_mode", rb.get("microphone_mode") == REQUIRED_MIC_MODE, str(rb.get("microphone_mode")))
    gain, settable = rb.get("input_gain"), rb.get("input_gain_settable")
    target, recorded = study_gain(rb.get("route_port_name")), rb.get("input_gain_target")
    in_step = recorded is None or abs(recorded - target) <= INPUT_GAIN_TOL
    add("rule_input_gain_pinned", not settable or (gain is not None and abs(gain - target) <= INPUT_GAIN_TOL and in_step),
        f"{gain} ({f'settable, pinned gain {target:g} for {rb.get(chr(114) + 'oute_port_name')}' if settable else 'fixed by the route'})"
        + ("" if in_step else f"; the app recorded target {recorded:g} but this checker's table says {target:g} — app build and checker out of step"))

    audio = md.get("audio")
    anchor = md.get("audio_anchor")
    if audio is None:
        add("frames_match", False, "metadata.audio is null (recording never ran or never stopped cleanly)")
    else:
        fw = audio.get("frames_written")
        add("frames_match", nframes is not None and fw == nframes, f"metadata {fw} vs wav {nframes}")
        dropouts = audio.get("dropouts", 0)
        add("dropouts", dropouts == 0, f"{dropouts} buffer discontinuities")
    if audio is not None and nframes:
        total, steps, excused = audio_rails(path, md)
        bad = [(st, r, m) for st, r, m in steps if m and r / m > RAIL_MAX_FRACTION]
        add("audio_rails", not bad,
            ("; ".join(f"{st} {r} on the rails ({100 * r / m:.3f} %)" for st, r, m in bad) + " — clipped: lower the gain or move the mic")
            if bad else f"{total} samples on the rails ({excused} excused around knock/clap marks); no step over {100 * RAIL_MAX_FRACTION:g} %")
        meta = (md.get("audio") or {}).get("clipped_samples")
        add("audio_rails_match_metadata", meta == total,
            f"metadata clipped_samples {meta} vs {total} on the rails in the wav"
            + ("" if meta == total else " — app builds before 2026-10-14 count only samples beyond ±1.0"))

    schema = md.get("schema_version", 0)
    if schema >= 1:
        imu = md.get("imu")
        if imu is None:
            add("imu_missing", False, "schema ≥ 1 bundle without an imu section")
        else:
            check_imu(path, imu, anchor, audio, add)
    if schema >= 2:
        strap = md.get("strap")
        if strap is None:
            add("strap_absent", True, "no strap in this recording (optional instrument)")
        else:
            check_strap_section(path, strap, add)
    if schema >= 3:
        check_session_section(path, md, anchor, audio, add)
    return results


# ---------------------------------------------------------------- IMU (schema ≥ 1)

def read_imu(path: Path):
    """imu_<R>.csv → {sensor: [(t_ns, x, y, z), …]} in file order. Raises ValueError on a bad row."""
    out = {}
    with path.open(newline="") as f:
        r = csv.reader(f)
        header = next(r)
        if header != ["t_ns", "sensor", "x", "y", "z"]:
            raise ValueError(f"header {header!r}")
        for row in r:
            if len(row) != 5:
                raise ValueError(f"row {row!r}")
            out.setdefault(row[1], []).append((int(row[0]), float(row[2]), float(row[3]), float(row[4])))
    return out


def check_imu(path, imu, anchor, audio, add):
    imu_path = path / (imu.get("file") or "imu_A.csv")
    add("imu_exists", imu_path.exists(), str(imu_path))
    if not imu_path.exists():
        return
    try:
        rows = read_imu(imu_path)
        add("imu_parses", True, ", ".join(f"{k}: {len(v)}" for k, v in rows.items()))
    except (ValueError, OSError) as e:
        add("imu_parses", False, str(e))
        return
    add("imu_both_sensors", set(rows) >= {"acc", "gyr"}, str(sorted(rows)))
    req = imu.get("requested_hz") or 100.0
    for s in ("acc", "gyr"):
        ts = [t for t, *_ in rows.get(s, [])]
        if len(ts) < 2:
            add(f"imu_rate_{s}", False, f"{len(ts)} samples")
            continue
        hz = (len(ts) - 1) / ((ts[-1] - ts[0]) / 1e9)
        add(f"imu_rate_{s}", abs(hz - req) <= 0.10 * req, f"{hz:.1f} Hz (requested {req:g})")
    mono = all(all(b > a for a, b in zip(ts, ts[1:])) for ts in ([t for t, *_ in v] for v in rows.values()))
    add("imu_monotonic", mono, "per-sensor t_ns strictly increasing" if mono else "t_ns goes backwards")
    d = sum(imu.get(s, {}).get("dropouts", 0) for s in ("acc", "gyr"))
    add("imu_dropouts", d == 0, f"{d} gaps > 1.5× interval")
    if anchor and audio:
        a0 = anchor["host_time_ns"]
        a1 = a0 + int(audio["duration_s"] * 1e9)
        all_t = [t for v in rows.values() for t, *_ in v]
        ok = min(all_t) >= a0 - 1_000_000_000 and max(all_t) <= a1 + 1_000_000_000
        add("imu_within_audio", ok, f"imu [{min(all_t)}, {max(all_t)}] vs audio [{a0}, {a1}] ±1 s")
    delta = imu.get("clock_delta_ms")
    add("imu_clock_delta", delta is not None and -5.0 <= delta <= 50.0, f"{delta} ms (first acc sample − start host time)")


# ---------------------------------------------------------------- strap (schema ≥ 2)

def read_strap_stream(path: Path):
    """h10_ecg.csv / h10_acc.csv → [(arrival_host_ns, polar_ts_ns, [values…]), …] in file order."""
    out = []
    with path.open(newline="") as f:
        r = csv.reader(f)
        header = next(r)
        if header[:2] != ["arrival_host_ns", "polar_ts_ns"]:
            raise ValueError(f"header {header!r}")
        for row in r:
            if len(row) != len(header):
                raise ValueError(f"row {row!r}")
            out.append((int(row[0]), int(row[1]), [float(v) for v in row[2:]]))
    return out


STARTUP_S = 15.0   # the H10 ACC stream can open with a burst of mis-stamped samples (E0929 run)


def startup_trim(rows, gap_max_s=1.0, startup_s=STARTUP_S):
    """Index of the first sample after a start-up transient: the last Polar-timestamp gap > gap_max_s whose
    sample ARRIVED within startup_s of the first. Returns (index, polar-time span trimmed in s).
    Gaps later in the recording are never trimmed; they stay failures."""
    if len(rows) < 2:
        return 0, 0.0
    a0 = rows[0][0]
    k = 0
    for j in range(1, len(rows)):
        if rows[j][0] - a0 > startup_s * 1e9:
            break
        if (rows[j][1] - rows[j - 1][1]) / 1e9 > gap_max_s:
            k = j
    return k, (rows[k][1] - rows[0][1]) / 1e9


def check_strap_section(path, strap, add):
    files = ["h10_rr.csv", "h10_ecg.csv", "h10_acc.csv"]
    missing = [f for f in files if not (path / f).exists()]
    add("strap_files_exist", not missing, "missing: " + ", ".join(missing) if missing else ", ".join(files))
    if missing:
        return
    try:
        with (path / "h10_rr.csv").open(newline="") as f:
            r = csv.reader(f)
            if next(r) != ["arrival_host_ns", "hr", "rr_ms", "contact"]:
                raise ValueError("rr header")
            n_rr = sum(1 for _ in r)
        add("strap_rr_parses", True, f"{n_rr} rows")
    except (ValueError, OSError) as e:
        add("strap_rr_parses", False, str(e))
    streams = {}
    for key, name in (("ecg", "h10_ecg.csv"), ("acc", "h10_acc.csv")):
        try:
            streams[key] = read_strap_stream(path / name)
            add(f"strap_{key}_parses", True, f"{len(streams[key])} samples")
        except (ValueError, OSError) as e:
            add(f"strap_{key}_parses", False, str(e))
    for key, default_hz, tol in (("ecg", 130.0, 0.05), ("acc", 100.0, 0.10)):
        rows = streams.get(key)
        if rows is None:
            continue
        chosen = float(((strap.get(key) or {}).get("chosen") or {}).get("sample_rate", default_hz))
        k, trimmed_s = startup_trim(rows)
        ts = [p for _, p, _ in rows[k:]]
        if len(ts) < 2:
            add(f"strap_{key}_rate", False, f"{len(ts)} samples")
            continue
        hz = (len(ts) - 1) / ((ts[-1] - ts[0]) / 1e9)
        note = f"; start-up transient: {k} samples / {trimmed_s:.1f} s of Polar time excluded" if k else ""
        add(f"strap_{key}_rate", abs(hz - chosen) <= tol * chosen, f"{hz:.1f} Hz (chosen {chosen:g}){note}")
    mono = all(all(b > a for a, b in zip(ts, ts[1:])) for ts in ([p for _, p, _ in v] for v in streams.values()))
    add("strap_polar_ts_monotonic", mono, "polar_ts_ns strictly increasing per stream" if mono else "polar_ts_ns goes backwards")
    offered_ok = all(((strap.get(k) or {}).get("offered") or {}) for k in ("ecg", "acc"))
    add("strap_settings_logged", offered_ok, "ecg/acc offered settings present" if offered_ok else "offered settings missing (requestStreamSettings not recorded)")
    d = strap.get("disconnects", 0)
    add("strap_disconnects", d == 0, f"{d} disconnects during the recording")


# ---------------------------------------------------------------- session (schema ≥ 3)

def validate_manifest(m):
    """Mirror of Ray's watch.js validateManifest; returns a list of problems (empty = valid)."""
    p = []
    if not isinstance(m, dict) or m.get("schema_version") != MANIFEST_SCHEMA or m.get("complete") is not True:
        p.append("schema_version/complete")
        return p
    if not isinstance(m.get("session_id"), str) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,100}", m["session_id"]):
        p.append("session_id")
    files = m.get("files")
    if not isinstance(files, list) or not 1 <= len(files) <= 63:
        p.append("files count")
        return p
    seen = set()
    for f in files:
        path = f.get("path", "") if isinstance(f, dict) else ""
        ok = isinstance(path, str) and 0 < len(path) <= 300 and not path.startswith("/") and not re.search(r"[\\:\0]", path) \
            and all(part not in ("", ".", "..") for part in path.split("/"))
        base = path.split("/")[-1] if isinstance(path, str) else ""
        ok = ok and (re.search(r"\.(wav|m4a|csv|json)$", path, re.I) or base == "checksums.sha256") and base != "ready.json" and path not in seen
        if not ok:
            p.append(f"path {path!r}")
        if not isinstance(f, dict) or not isinstance(f.get("size_bytes"), int) or f["size_bytes"] < 0 or not re.fullmatch(r"[a-fA-F0-9]{64}", str(f.get("sha256", ""))):
            p.append(f"size/sha256 {path!r}")
        seen.add(path)
    if m.get("audio_file") not in seen or not re.search(r"\.(wav|m4a)$", str(m.get("audio_file")), re.I):
        p.append("audio_file")
    return p


def effective_events(rows):
    """Apply `undo` marks: each removes the latest remaining mark (events.csv stays append-only).
    rows: [(host_time_ns, label, note)]. Returns (effective rows, problems)."""
    eff, problems = [], []
    for t, label, note in rows:
        if label != "undo":
            eff.append((t, label, note))
            continue
        if not eff:
            problems.append(f"undo at {t} with nothing to undo")
            continue
        undone = eff.pop()
        if note and note != undone[1]:
            problems.append(f"undo at {t} names {note!r} but the latest mark was {undone[1]!r}")
    return eff, problems


def read_events_effective(bundle: Path):
    """events.csv → effective [(host_time_ns, label, note)] (after undo)."""
    with (bundle / "events.csv").open(newline="") as f:
        rows = [(int(r["host_time_ns"]), r["label"], r.get("note") or "") for r in csv.DictReader(f)]
    return effective_events(rows)[0]


def _sha256(path: Path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def check_session_section(path, md, anchor, audio, add):
    ev_path = path / "events.csv"
    add("events_exists", ev_path.exists(), str(ev_path))
    if ev_path.exists():
        try:
            with ev_path.open(newline="") as f:
                r = csv.reader(f)
                header = next(r)
                if header[:2] != ["host_time_ns", "label"]:
                    raise ValueError(f"header {header!r}")
                raw = [(int(x[0]), x[1], x[2] if len(x) > 2 else "") for x in r if x]
            eff, undo_problems = effective_events(raw)
            undone = sum(1 for _, l, _ in raw if l == "undo")
            rows = [(t, l) for t, l, _ in raw]
            add("events_parses", not undo_problems, f"{len(raw)} events, {undone} undone" + (("; " + "; ".join(undo_problems)) if undo_problems else ""))
            unknown = sorted({l for _, l in rows if not LABEL_RE.match(l)})
            add("events_labels_known", not unknown, "unknown: " + ", ".join(unknown) if unknown else "all labels in the runbook vocabulary")
            ts = [t for t, _ in rows]
            add("events_monotonic", all(b >= a for a, b in zip(ts, ts[1:])), "host_time_ns non-decreasing")
            if anchor and audio and rows:
                a0 = anchor["host_time_ns"]
                a1 = a0 + int(audio["duration_s"] * 1e9)
                add("events_within_audio", min(ts) >= a0 - 2_000_000_000 and max(ts) <= a1 + 2_000_000_000, f"[{min(ts)}, {max(ts)}] vs audio ±2 s")
            add("events_has_end", any(l in ("session_end", "aborted") for _, l, _ in eff), "session_end or aborted present (after undo)")
            moved = [n for _, l, n in raw if l == "note" and n.startswith("input gain changed")]
            add("input_gain_stable", not moved, "; ".join(moved) if moved else "no mid-session gain change")
        except (ValueError, OSError) as e:
            add("events_parses", False, str(e))
    s = md.get("session")
    ok = isinstance(s, dict) and re.fullmatch(r"TEST|P\d\d", str(s.get("participant_code", ""))) and s.get("phone_role") in ("A", "B", "C") \
        and bool(s.get("placement")) and path.name.startswith(str(s.get("participant_code")) + "_")
    add("session_section", bool(ok), f"code {s.get('participant_code') if isinstance(s, dict) else None}, role {s.get('phone_role') if isinstance(s, dict) else None}, folder {path.name}")
    if isinstance(s, dict) and s.get("placement"):
        # The placement is typed by the experimenter; the route is what iOS saw. They must agree (E1007-1: a Razer boom
        # headset filed as "earpods"). The mic itself is on record in readbacks.route_port_name either way.
        rb = md.get("readbacks") or {}
        port, pname, placement = rb.get("route_port_type"), str(rb.get("route_port_name") or ""), s.get("placement")
        if placement == "earpods":
            fits = port in ("MicrophoneWired", "USBAudio") and "earpods" in pname.lower()
        elif placement == "boom":
            fits = port in ("MicrophoneWired", "USBAudio")
        else:   # handlebar_mount, pocket, desk: the phone's own mic
            fits = port == "MicrophoneBuiltIn"
        add("placement_matches_route", fits, f"placement {placement} vs route {port} ({pname})")
    cs = path / "checksums.sha256"
    if cs.exists():
        bad = []
        lines = [l for l in cs.read_text().splitlines() if l.strip()]
        for line in lines:
            digest, name = line.split("  ", 1)
            if not (path / name).exists() or _sha256(path / name) != digest.lower():
                bad.append(name)
        add("checksums_match", not bad, "mismatch: " + ", ".join(bad) if bad else f"{len(lines)} files verified")
    else:
        add("checksums_match", False, "checksums.sha256 missing")
    rj = path / "ready.json"
    if rj.exists():
        try:
            m = json.loads(rj.read_text())
            problems = validate_manifest(m)
            for f in m.get("files", []) if isinstance(m, dict) else []:
                fp = path / f["path"]
                if not fp.exists() or fp.stat().st_size != f["size_bytes"] or _sha256(fp) != f["sha256"].lower():
                    problems.append(f"content {f['path']!r}")
            add("ready_json_valid", not problems, "; ".join(problems) if problems else f"{len(m.get('files', []))} files, session {m.get('session_id')}")
        except (ValueError, OSError, KeyError, TypeError) as e:
            add("ready_json_valid", False, str(e))
    else:
        add("ready_json_valid", False, "ready.json missing")


def main(argv):
    if len(argv) != 1:
        print(__doc__)
        return 2
    path = Path(argv[0]).expanduser().resolve()
    results = check_bundle(path)
    width = max(len(r) for r, _, _ in results)
    for rule, ok, detail in results:
        print(f"{'PASS' if ok else 'FAIL'}  {rule.ljust(width)}  {detail}")
    failed = [r for r, ok, _ in results if not ok]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed" + (f" — FAILED: {', '.join(failed)}" if failed else ""))
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
