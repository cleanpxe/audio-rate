"""Parity check: features.windows + labels.targets against the frozen FR1201R training table (master store).

Builds the seven training sessions' windows from their merged bundles, labels them (ages from the master store's
participant_inputs.json; the two confirmed resting-HR overrides from their master-store review files, as the frozen
builder does), and compares resting HR, HRmax, window HR and %HRR with `derived/labels-ecg-2026-11-24/data7`.
Prints only counts and differences, never data. Skips (exit 0) when the master store is absent.

    python -m labels.parity_fr1201r [--master /path/to/AudioRate-master]
"""
import argparse
import json
import sys
from pathlib import Path

from features.parity_fr1201r import TRIALS
from features.windows import build_windows
from labels.targets import label_session

CONFIRMED_REST = {  # as in the frozen build_data.py: confirmed inputs from earlier reviews override the automatic rest HR
    'P03_2026-11-15_Combined': ('derived/P03_training_redo_2026-11-15/review-2026-11-15/label_inputs.json', 'rest_hr_bpm'),
    'P07_2026-11-18_Combined': ('derived/P07_2026-11-18/ingestion-2026-11-22/session_manifest.json', 'rest_input.rest_bpm_provisional'),
}


def _dotted(d, key):
    for part in key.split('.'):
        d = d[part]
    return d


TOL = 1e-6  # bpm / %HRR; the ported beat-timing code can differ from the frozen chain by floating-point rounding (~1e-9)


def _close(a, b, tol=TOL):
    return (a is None and b is None) or (a is not None and b is not None and abs(a - b) <= tol)


def _diff(a, b):
    return 0.0 if (a is None or b is None) else abs(a - b)


def main(argv=None):
    ap = argparse.ArgumentParser(); ap.add_argument('--master', type=Path, default=Path.home() / 'AudioRate-master')
    a = ap.parse_args(argv)
    ref = a.master / 'derived/labels-ecg-2026-11-24/data7'
    if not ref.exists():
        print(f'skipped: no master store at {a.master}'); return 0
    ref_rows = json.loads((ref / 'windows.json').read_text()); ref_sess = {s['trial']: s for s in json.loads((ref / 'sessions.json').read_text())['sessions']}
    ages = json.loads((a.master / 'derived/participant_inputs.json').read_text())['participants']
    rows, sess_bad = [], []
    for t in TRIALS:
        r, _h, s = build_windows(a.master / 'merged' / t)
        override = None
        if t in CONFIRMED_REST:
            path, key = CONFIRMED_REST[t]; override = float(_dotted(json.loads((a.master / path).read_text()), key))
        lab, info = label_session(a.master / 'merged' / t, r, s, ages[s['subject']]['age'], override)
        rows += lab
        if not (_close(info['rest_bpm'], ref_sess[t]['rest_bpm']) and _close(info['hrmax'], ref_sess[t]['hrmax'])):
            sess_bad.append(t)
        print(f"{t}: rest {info['rest_bpm']:.2f} (frozen {ref_sess[t]['rest_bpm']:.2f}), HRmax {info['hrmax']:.1f}", flush=True)
    n = len(rows) == len(ref_rows)
    hr_bad = sum(not _close(x['hr'], y['hr']) for x, y in zip(rows, ref_rows))
    tg_bad = sum(not _close(x['target'], y['target']) for x, y in zip(rows, ref_rows))
    labelled = sum(x['target'] is not None for x in rows)
    exact = sum(x['hr'] == y['hr'] and x['target'] == y['target'] for x, y in zip(rows, ref_rows))
    hr_max = max(_diff(x['hr'], y['hr']) for x, y in zip(rows, ref_rows)); tg_max = max(_diff(x['target'], y['target']) for x, y in zip(rows, ref_rows))
    print(f'windows {len(rows)} / {len(ref_rows)}; labelled {labelled}; bit-identical {exact}; max difference: window HR {hr_max:.2g} bpm, %HRR {tg_max:.2g}')
    print(f'beyond tolerance {TOL:g}: window HR {hr_bad}, %HRR {tg_bad}; labelled/unlabelled pattern identical: {all((x["target"] is None) == (y["target"] is None) for x, y in zip(rows, ref_rows))}; sessions with rest/HRmax differing: {sess_bad or "none"}')
    ok = n and hr_bad == 0 and tg_bad == 0 and not sess_bad and all((x['target'] is None) == (y['target'] is None) for x, y in zip(rows, ref_rows))
    print('PARITY OK' if ok else 'PARITY FAILED'); return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
