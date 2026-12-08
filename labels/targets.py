"""Window table -> %HRR targets for FR1201R.

Port of the label part of the frozen master-store builder (`build_data.py` rest HR and HRmax, `build_labels.py`
targets); it must give identical labels (`python -m labels.parity_fr1201r`).

- **Resting HR:** the median of clean RR heart rates in the session's seated-rest interval (from `features.windows`),
  taken from the first recorded segment. Clean = contact-positive, 250-2000 ms, within 20 % of the median of the 11
  surrounding intervals. Fewer than 60 clean beats -> refuse (never let a missing rest silently blank every target).
  A confirmed resting HR from an earlier review may override the automatic one (participant input, outside the repo).
- **HRmax:** Tanaka, 208 - 0.7 x age (age from the participant-inputs file, outside the repo).
- **Window HR:** the time-weighted mean of ECG-timed beat HR over the window (`labels.ecg_timed`); no target unless
  >= 90 % of the window is covered and no beat gap exceeds 2.5 s.
- **Target:** %HRR = 100 (HR - rest) / (HRmax - rest).

Participant inputs file (local JSON, never committed):
    {"participants": {"P05": {"age": <years>}}, "rest_overrides": {"<session folder>": <bpm>}}
"""
import argparse
import csv
import json
import shutil
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

from labels.ecg_timed import bundle_beats, window_hr

MIN_REST_BEATS = 60


def hrmax_tanaka(age):
    return 208 - 0.7 * age


def percent_hrr(hr, rest, hrmax):
    return 100 * (hr - rest) / (hrmax - rest)


def clean_rr(rr_rows):
    """{segment: [(elapsed_s, hr_bpm)]}: contact-positive RR in 250-2000 ms, 11-interval local-median 20 % screen."""
    by_seg = defaultdict(list)
    for r in rr_rows:
        if r['contact'] == '1' and r['rr_ms'] and 250 <= float(r['rr_ms']) <= 2000:
            by_seg[int(r['source_session_index'])].append((float(r['elapsed_host_s']), float(r['rr_ms'])))
    out = {}
    for seg, vals in by_seg.items():
        rr = np.array([v for _, v in vals])
        out[seg] = [(t, 60000 / v) for i, (t, v) in enumerate(vals) if abs(v - np.median(rr[max(0, i - 5):i + 6])) <= .2 * np.median(rr[max(0, i - 5):i + 6])]
    return out


def rest_hr(rr_rows, rest_interval, first_segment):
    """(median resting HR, number of clean beats) over [lo, hi) in the first recorded segment; refuses < 60 beats."""
    lo, hi = rest_interval
    vals = [hr for t, hr in clean_rr(rr_rows).get(first_segment, []) if lo <= t < hi]
    if len(vals) < MIN_REST_BEATS:
        raise ValueError(f'only {len(vals)} clean RR beats in the seated-rest interval {lo:.0f}-{hi:.0f} s (need {MIN_REST_BEATS})')
    return float(np.median(vals)), len(vals)


def label_rows(rows, beats, rest, hrmax):
    """Add `hr` and `target` to each window row (None where the window has no usable beats)."""
    out = []
    for r in rows:
        t, hr, _ = beats.get(r['segment'], (np.array([]), np.array([]), {}))
        h = window_hr(t, hr, r['start']) if len(t) else None
        out.append({**r, 'hr': h, 'target': None if h is None else float(percent_hrr(h, rest, hrmax))})
    return out


def label_session(bundle, rows, session, age, rest_override=None):
    """Label one session's windows. Returns (rows with hr/target, info with rest HR, HRmax and per-segment beat QA)."""
    bundle = Path(bundle)
    with (bundle / 'h10_rr.csv').open(newline='') as f:
        rr_rows = list(csv.DictReader(f))
    with (bundle / 'audio_segments.csv').open(newline='') as f:
        first = next(int(s['source_session_index']) for s in csv.DictReader(f) if s['kind'] == 'recorded')
    rest_auto, n_rest = rest_hr(rr_rows, session['rest_interval'], first)
    rest = float(rest_override) if rest_override is not None else rest_auto
    hrmax = hrmax_tanaka(age)
    beats = bundle_beats(bundle)
    info = dict(trial=session['trial'], rest_bpm=rest, rest_auto=rest_auto, rest_beats=n_rest, rest_override=rest_override is not None,
                hrmax=hrmax, beat_qa={seg: {k: v for k, v in q.items() if k != 'run_qa'} for seg, (_, _, q) in beats.items()})
    return label_rows(rows, beats, rest, hrmax), info


def _inside_repo(path):
    return Path(path).resolve().is_relative_to(Path(__file__).resolve().parents[1])


def main(argv=None):
    ap = argparse.ArgumentParser(description='Add ECG-timed %HRR targets to a window table from features.windows.')
    ap.add_argument('windows', type=Path, help='folder written by features.windows (windows.json, sessions.json)')
    ap.add_argument('--merged', type=Path, required=True, help='folder holding the merged session bundles')
    ap.add_argument('--inputs', type=Path, required=True, help='participant inputs JSON (ages, rest overrides), outside the repo')
    ap.add_argument('--out', type=Path, required=True, help='output folder, outside the repo')
    a = ap.parse_args(argv)
    if _inside_repo(a.out) or _inside_repo(a.inputs):
        sys.exit('refusing: --out and --inputs must be outside the repo; they hold participant data')
    rows = json.loads((a.windows / 'windows.json').read_text()); sessions = json.loads((a.windows / 'sessions.json').read_text())['sessions']
    inputs = json.loads(a.inputs.read_text()); overrides = inputs.get('rest_overrides', {})
    out_rows, infos = [], []
    for s in sessions:
        age = inputs['participants'][s['subject']]['age']
        r, info = label_session(a.merged / s['trial'], [x for x in rows if x['trial'] == s['trial']], s, age, overrides.get(s['trial']))
        out_rows += r; infos.append(info)
        n = sum(x['target'] is not None for x in r)
        print(f"{s['trial']}: rest {info['rest_bpm']:.1f} bpm ({info['rest_beats']} beats{', confirmed override' if info['rest_override'] else ''}), {n} of {len(r)} windows labelled", flush=True)
    a.out.mkdir(parents=True, exist_ok=True)
    (a.out / 'windows.json').write_text(json.dumps(out_rows))
    (a.out / 'labels.json').write_text(json.dumps(dict(sessions=infos), indent=1))
    for name in ('sessions.json', 'features.npz'):          # so --out is a complete table for model.fr1201r.evaluate
        shutil.copyfile(a.windows / name, a.out / name)


if __name__ == '__main__':
    main()
