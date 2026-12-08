"""Parity check: model.fr1201r fit, filter and evaluation against the frozen FR1201R (master store).

On the frozen training table (`derived/labels-ecg-2026-11-24/data7`), with this repo's inputs:
- the held-out-by-person MAE per person must equal `frozen-FR1201R/spec.json`;
- a fit on all six people must give raw predictions identical to `frozen-FR1201R/reference_predictions_raw.npy`
  (predictions are compared, not pickle bytes).
Prints only aggregate numbers. Skips (exit 0) when the master store is absent.

    python -m model.fr1201r.parity_model [--master /path/to/AudioRate-master]
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

from model.fr1201r import evaluate as E
from model.fr1201r import fit as Ft

TOL = 1e-9


def main(argv=None):
    ap = argparse.ArgumentParser(); ap.add_argument('--master', type=Path, default=Path.home() / 'AudioRate-master')
    a = ap.parse_args(argv)
    data = a.master / 'derived/labels-ecg-2026-11-24/data7'; frozen = a.master / 'derived/frozen-FR1201R'
    if not data.exists() or not frozen.exists():
        print(f'skipped: no master store at {a.master}'); return 0
    spec = json.loads((frozen / 'spec.json').read_text())
    rows, X = E.load(data)
    pred, per = E.held_out(rows, X, spec['output']['tau_up'], spec['output']['tau_down'])
    want = spec['dev_estimate']['per_participant_mae']
    diff = {s: abs(per[s]['mae'] - want[s]) for s in want}
    mean = float(np.mean([m['mae'] for m in per.values()]))
    print('held out by person:', {s: round(m['mae'], 3) for s, m in per.items()}, f'| mean {mean:.4f} (frozen {spec["dev_estimate"]["lopo"]["mae"]:.4f})')
    print(f'selection score {E.selection_score(rows, pred, per):.4f} (frozen {spec["dev_estimate"]["lopo"]["selection_score"]:.4f})')
    y = np.array([np.nan if r['target'] is None else r['target'] for r in rows], dtype=float)
    full = Ft.fit(X, y, rows, np.flatnonzero(E.scored(rows)))
    raw = full.predict(X); ref = np.load(frozen / 'reference_predictions_raw.npy')
    same = raw.shape == ref.shape and np.array_equal(raw, ref)
    print(f'full-fit raw predictions: {raw.shape[0]} windows; identical to the frozen reference: {same}; max |difference| {np.max(np.abs(raw - ref)):.2g}')
    ok = set(per) == set(want) and max(diff.values()) <= TOL and same
    print('PARITY OK' if ok else 'PARITY FAILED'); return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
