"""Session bundle -> the 10 s window table FR1201R is built on.

Port of the window-building part of the frozen master-store builder (`frozen-FR1201R/code/build_data.py`); it must
give identical windows and audio measurements (`python -m features.parity_fr1201r`). Labels are not made here
(`labels/targets.py`, port step 2).

Per merged session bundle:
- phases come from the effective events (undo applied); restart tap-throughs are dropped: a phase mark followed by
  another phase mark within 10 s, or a mark repeating the phase already running, does not open a new phase;
- windows are 10 s on a 5 s hop, inside each recorded segment, so no window touches a zero-filled gap;
- `masked`: the window overlaps -5 s to +15 s around a rating (`rpe*`), speech, note, clap or knock mark;
- `protocol`: the window lies inside a protocol phase and is not masked;
- `rest_window`: inside the last 180 s of the seated rest (ending no later than the first recorded segment), unmasked;
- clipping: share of samples at the rails, the longest run on them (ms), and whether any sample clipped;
- audio measurements: `features.hand.extract_window` on the window's native-rate PCM.

Outputs are participant data: write them outside the repo (the CLI refuses a path inside it).
"""
import argparse
import csv
import hashlib
import json
import math
import sys
import wave
from pathlib import Path

import numpy as np

from eval.check_capture import effective_events
from features.hand import FEATURE_NAMES, extract_window

PROTOCOL = {'warmup', 'stage_1', 'stage_2', 'stage_3', 'stage_4', 'bout', 'recovery1', 'recovery2'}
MASK_LABELS = ('speech', 'note', 'clap', 'knock')
TAP_THROUGH_S = 10.0
REST_S = 180.0
MASK_BEFORE_S, MASK_AFTER_S = 5.0, 15.0
WINDOW_S, HOP_S = 10, 5
VERIFIED_FILES = ('audio_A.wav', 'events.csv', 'h10_rr.csv', 'h10_ecg.csv', 'imu_A.csv', 'audio_segments.csv')


def _read_csv(path):
    with open(path, newline='') as f:
        return list(csv.DictReader(f))


def _sha256(path):
    with open(path, 'rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def phases_for(events):
    """events: [(elapsed_s, label)], effective and sorted -> [(start, end, phase)]."""
    starts = [(t, label.removesuffix('_start')) for t, label in events
              if label.endswith('_start') and label != 'recording_start']
    kept, active = [], None
    for i, (t, phase) in enumerate(starts):
        nxt = starts[i + 1][0] if i + 1 < len(starts) else None
        if nxt is not None and nxt - t < TAP_THROUGH_S:
            continue
        if phase == active:
            continue
        kept.append((t, phase))
        active = phase
    # 'aborted' marks an interrupted part, not the end of a merged session; only the final session_end closes it.
    end = max((t for t, label in events if label == 'session_end'), default=math.inf)
    return [(t, min(n, end), p) for (t, p), (n, _) in zip(kept, kept[1:] + [(end, None)]) if t < min(n, end)]


def verify_bundle(bundle):
    """Check the bundle's files against ready.json; returns {name: sha256}. Raises on any mismatch."""
    ready = json.loads((bundle / 'ready.json').read_text())
    hashes = {}
    for item in ready['files']:
        if item['path'] in VERIFIED_FILES:
            if _sha256(bundle / item['path']) != item['sha256']:
                raise ValueError(f'{bundle.name}/{item["path"]} changed since merge')
            hashes[item['path']] = item['sha256']
    return hashes


def session_events(bundle):
    """Effective events as [(elapsed_s, label)], relative to the bundle's host time origin."""
    md = json.loads((bundle / 'metadata.json').read_text())
    origin = int(md['time_origin_host_ns'])
    raw = sorted(((int(r['host_time_ns']), r['label'], r.get('note') or '') for r in _read_csv(bundle / 'events.csv')),
                 key=lambda x: x[0])
    return [((t - origin) / 1e9, label) for t, label, _ in effective_events(raw)[0]]


def recorded_segments(bundle):
    return [s for s in _read_csv(bundle / 'audio_segments.csv') if s['kind'] == 'recorded']


def rest_interval(phases, segments, rate=48000):
    """Last REST_S seconds of the seated rest, ending no later than the end of the first recorded segment."""
    rest = next((p for p in phases if p[2] == 'rest'), None)
    if rest is None:
        raise ValueError('session has no seated-rest phase')
    first_end = float(segments[0]['start_elapsed_s']) + int(segments[0]['frame_count']) / rate
    hi = min(rest[1], first_end)
    return max(rest[0], hi - REST_S), hi


def build_windows(bundle, verify=True):
    """One merged bundle -> (rows, hand, session). rows: list of dicts (no targets); hand: (n, 6) audio measurements;
    session: phases, rest interval, segments, participant code, placement, input hashes."""
    bundle = Path(bundle)
    hashes = verify_bundle(bundle) if verify else {}
    md = json.loads((bundle / 'metadata.json').read_text())
    subject = md['session']['participant_code']
    trial = bundle.name
    events = session_events(bundle)
    phases = phases_for(events)
    segs = recorded_segments(bundle)
    marks = [t for t, label in events if label.startswith('rpe') or label in MASK_LABELS]
    rows, hand = [], []
    with wave.open(str(bundle / 'audio_A.wav'), 'rb') as w:
        rate = w.getframerate()
        if not (rate in (16000, 48000) and w.getnchannels() == 1 and w.getsampwidth() == 2):
            raise ValueError(f'{trial}: expected mono 16-bit PCM at 16 or 48 kHz')
        rest_lo, rest_hi = rest_interval(phases, segs, rate)
        for s in segs:
            idx, f0, n = int(s['source_session_index']), int(s['start_frame']), int(s['frame_count'])
            s0 = float(s['start_elapsed_s'])
            for local in range(0, n // rate - (WINDOW_S - 1), HOP_S):
                a, z = s0 + local, s0 + local + WINDOW_S
                ph = next(((lo, p) for lo, hi, p in phases if lo <= a and z <= hi), (None, 'boundary'))
                masked = any(a < t + MASK_AFTER_S and z > t - MASK_BEFORE_S for t in marks)
                w.setpos(f0 + local * rate)
                pcm = np.frombuffer(w.readframes(WINDOW_S * rate), dtype='<i2')
                rails = np.abs(pcm.astype(np.int32)) >= 32766
                edges = np.diff(np.r_[False, rails, False].astype(np.int8))
                run = max(np.flatnonzero(edges == -1) - np.flatnonzero(edges == 1), default=0)
                rows.append(dict(subject=subject, trial=trial, segment=idx, local=local, start=a, end=z,
                                 phase=ph[1], phase_start=ph[0], protocol=ph[1] in PROTOCOL and not masked,
                                 masked=masked, rest_window=(rest_lo <= a and z <= rest_hi and not masked),
                                 rail_fraction=float(rails.mean()), max_run_ms=float(run) / (rate / 1000),
                                 clipped=bool(rails.any())))
                hand.append(extract_window(pcm, rate))
    session = dict(subject=subject, trial=trial, phases=phases, rest_interval=[rest_lo, rest_hi],
                   device=md['session'].get('placement'),
                   segments=[[float(s['start_elapsed_s']), float(s['end_elapsed_s'])] for s in segs], input_hashes=hashes)
    return rows, np.array(hand).reshape(-1, len(FEATURE_NAMES)), session


def _inside_repo(path):
    repo = Path(__file__).resolve().parents[1]
    return Path(path).resolve().is_relative_to(repo)


def main(argv=None):
    ap = argparse.ArgumentParser(description='Build the FR1201R window table from merged session bundles.')
    ap.add_argument('bundles', nargs='+', type=Path, help='merged session bundle folders (participant data)')
    ap.add_argument('--out', required=True, type=Path, help='output folder, outside the repo')
    a = ap.parse_args(argv)
    if _inside_repo(a.out):
        sys.exit('refusing: --out is inside the repo; window tables are participant data')
    a.out.mkdir(parents=True, exist_ok=True)
    rows, hand, sessions = [], [], []
    for b in a.bundles:
        r, h, s = build_windows(b)
        rows += r; hand.append(h); sessions.append(s)
        print(f'{b.name}: {len(r)} windows, phases ' + ' '.join(f'{p}@{lo:.0f}' for lo, _, p in s['phases']), flush=True)
    np.savez_compressed(a.out / 'features.npz', hand=np.concatenate(hand))
    (a.out / 'windows.json').write_text(json.dumps(rows))
    (a.out / 'sessions.json').write_text(json.dumps(dict(sessions=sessions), indent=1))


if __name__ == '__main__':
    main()
