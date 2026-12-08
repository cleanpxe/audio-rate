"""Held-out-by-person evaluation of FR1201R (port step 4).

Port of the frozen `run_study.metrics` and the development estimate in `refreeze-fr1201r-2026-12-01/fit_fr1201r.py`:
each person is predicted by a tree fitted on the other people, then filtered (20/20). Scored windows are protocol
windows with a label (warm-up, stages, bout, recoveries; not the seated rest; not masked).

    python -m model.fr1201r.evaluate --data /path/outside/repo/data7     (windows.json, sessions.json, features.npz)

Prints only aggregate numbers.
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

from model.fr1201r import filter as Fl
from model.fr1201r import fit as Ft
from model.fr1201r.inputs import build_inputs


def _early(r):
    return r['phase_start'] is not None and r['end'] - r['phase_start'] <= 60


def metrics(rows, idx, pred):
    """MAE, signed bias, transition MAE (first 60 s of a phase) and late-recovery bias over scored windows; None if none."""
    sel = [k for k, i in enumerate(idx) if rows[i]['protocol'] and rows[i]['target'] is not None]
    if not sel:
        return None
    e = np.array([pred[k] - rows[idx[k]]['target'] for k in sel])
    part = lambda f: e[np.array([f(rows[idx[k]]) for k in sel])]
    trans = part(_early); late = part(lambda r: r['phase'].startswith('recovery') and not _early(r))
    return dict(n=len(e), mae=float(np.abs(e).mean()), bias=float(e.mean()),
                trans_mae=float(np.abs(trans).mean()) if len(trans) else 0.0,
                late_rec_bias=float(late.mean()) if len(late) else 0.0)


def scored(rows):
    return np.array([bool(r['protocol']) and r['target'] is not None for r in rows])


def held_out(rows, X, tau_up=Fl.TAU_UP, tau_down=Fl.TAU_DOWN):
    """(filtered predictions for every window, {subject: metrics}), each person predicted by a tree fitted without them."""
    y = np.array([np.nan if r['target'] is None else r['target'] for r in rows], dtype=float)
    subj = np.array([r['subject'] for r in rows]); sc = scored(rows)
    pred = np.full(len(rows), np.nan); per = {}
    for s in sorted(set(subj)):
        m = Ft.fit(X, y, rows, np.flatnonzero(sc & (subj != s)))
        idx = list(np.flatnonzero(subj == s))
        pred[idx] = Fl.catch_up(rows, idx, m.predict(X[idx]), tau_up, tau_down)
        per[str(s)] = metrics(rows, idx, pred[idx])
    return pred, per


def selection_score(rows, pred, per):
    """The pre-registered selection score: mean(MAE + 0.5 x transition MAE) + 0.5 x |pooled bias at >= 60 %HRR|."""
    y = np.array([np.nan if r['target'] is None else r['target'] for r in rows], dtype=float)
    hi = scored(rows) & (y >= 60)
    return float(np.mean([m['mae'] + 0.5 * m['trans_mae'] for m in per.values()]) + 0.5 * abs(np.mean((pred - y)[hi])))


def load(data):
    rows = json.loads((data / 'windows.json').read_text()); sessions = json.loads((data / 'sessions.json').read_text())['sessions']
    return rows, build_inputs(rows, np.load(data / 'features.npz')['hand'], sessions)


def main(argv=None):
    ap = argparse.ArgumentParser(); ap.add_argument('--data', type=Path, required=True)
    a = ap.parse_args(argv)
    rows, X = load(a.data)
    pred, per = held_out(rows, X)
    print('held out by person, 20/20 filter:', {s: round(m['mae'], 2) for s, m in per.items()})
    print(f"mean MAE {np.mean([m['mae'] for m in per.values()]):.4f}; selection score {selection_score(rows, pred, per):.3f}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
