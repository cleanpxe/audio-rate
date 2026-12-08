"""Parity check: features/windows.py against the frozen FR1201R training table (master store).

Rebuilds the seven FR1201R training sessions from their merged bundles and compares every window field this module
produces, and the six audio measurements, with `derived/labels-ecg-2026-11-24/data7` (windows.json, features.npz).
Prints only counts and differences, never data. Skips (exit 0) when the master store is absent, so it is safe to run
anywhere.

    python -m features.parity_fr1201r [--master /path/to/AudioRate-master]
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

from features.windows import build_windows

TRIALS = ['P02_2026-10-14_Combined', 'P03_2026-10-14_Combined', 'P03_2026-11-15_Combined', 'P04_2026-11-11_Combined',
          'P05_2026-11-15_Combined', 'P06_2026-11-18_Combined', 'P07_2026-11-18_Combined']
FIELDS = ['subject', 'trial', 'segment', 'local', 'start', 'end', 'phase', 'phase_start', 'protocol', 'masked',
          'rest_window', 'rail_fraction', 'max_run_ms', 'clipped']


def main(argv=None):
    ap = argparse.ArgumentParser(); ap.add_argument('--master', type=Path, default=Path.home() / 'AudioRate-master')
    a = ap.parse_args(argv)
    ref_dir = a.master / 'derived/labels-ecg-2026-11-24/data7'
    if not ref_dir.exists():
        print(f'skipped: no master store at {a.master}'); return 0
    ref_rows = json.loads((ref_dir / 'windows.json').read_text()); ref_hand = np.load(ref_dir / 'features.npz')['hand'].astype(float)
    rows, hand = [], []
    for t in TRIALS:
        r, h, _ = build_windows(a.master / 'merged' / t); rows += r; hand.append(h)
    hand = np.concatenate(hand)
    ok = len(rows) == len(ref_rows)
    print(f'windows: {len(rows)} built, {len(ref_rows)} in the frozen table')
    bad = {}
    for f in FIELDS:
        n = sum(1 for x, y in zip(rows, ref_rows) if not (x[f] == y[f] or (isinstance(x[f], float) and isinstance(y[f], float) and abs(x[f] - y[f]) < 1e-9)))
        if n: bad[f] = n
    same_nan = np.array_equal(np.isnan(hand), np.isnan(ref_hand)) if hand.shape == ref_hand.shape else False
    hdiff = float(np.nanmax(np.abs(hand - ref_hand))) if same_nan else float('inf')
    print('fields differing:', bad or 'none'); print(f'audio measurements: max |difference| {hdiff:.3g}, missing-value pattern identical: {same_nan}')
    ok = ok and not bad and same_nan and hdiff == 0.0
    print('PARITY OK' if ok else 'PARITY FAILED'); return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
