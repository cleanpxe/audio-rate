"""Parity check: model.fr1201r.inputs against the frozen FR1201R input builder (master store).

Builds the 14 inputs for the frozen training table (`derived/labels-ecg-2026-11-24/data7`) with this repo's code and
with the frozen `frozen-FR1201R/code` (imported read-only, no bytecode written into the sealed folder), and compares
them exactly. Prints only counts and differences. Skips (exit 0) when the master store is absent.

    python -m model.fr1201r.parity_inputs [--master /path/to/AudioRate-master]
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

from model.fr1201r.inputs import NAMES, build_inputs


def frozen_inputs(master, data):
    sys.dont_write_bytecode = True                       # never write __pycache__ into the sealed folder
    sys.path.insert(0, str(master / 'derived/frozen-FR1201R/code'))
    try:
        import frozen_model as fm, run_study as base     # noqa: E401
        rows, sess, F, _m, order = base.load(data)
        return fm.features(rows, F, order, sess), list(fm.NAMES)
    finally:
        sys.path.pop(0)


def main(argv=None):
    ap = argparse.ArgumentParser(); ap.add_argument('--master', type=Path, default=Path.home() / 'AudioRate-master')
    a = ap.parse_args(argv)
    data = a.master / 'derived/labels-ecg-2026-11-24/data7'
    if not data.exists():
        print(f'skipped: no master store at {a.master}'); return 0
    rows = json.loads((data / 'windows.json').read_text()); sessions = json.loads((data / 'sessions.json').read_text())['sessions']
    hand = np.load(data / 'features.npz')['hand']
    X = build_inputs(rows, hand, sessions)
    R, names = frozen_inputs(a.master, data)
    same_names = names == NAMES
    same_nan = np.array_equal(np.isnan(X), np.isnan(R))
    diff = np.where(np.isnan(X) & np.isnan(R), 0.0, np.abs(X - R))
    per = {n: float(np.nanmax(diff[:, j])) for j, n in enumerate(NAMES)}
    print(f'windows {X.shape[0]}; input names identical: {same_names}; missing-value pattern identical: {same_nan}')
    print('max |difference| per input:', {k: v for k, v in per.items() if v > 0} or 'all 0')
    ok = same_names and same_nan and max(per.values()) == 0.0
    print('PARITY OK (bit-identical)' if ok else 'PARITY FAILED'); return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
