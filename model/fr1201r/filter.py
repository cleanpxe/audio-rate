"""The FR1201R output: catch-up filter and seated-rest gate (port step 4).

Port of the frozen `run_study.kinetics` with FR1201R's 20 s rise / 20 s fall. Each 5 s step closes 1 - exp(-5/20), about
22%, of the gap to the tree's new estimate, up or down; the filter restarts at each recorded segment from the raw value.

The seated-rest gate (vault: Decision - Seated rest is calibration, output gated to zero) is a display step: rest windows
are shown as 0 and the filter state is left as the frozen chain computes it. Scoring uses protocol windows only, so the
gate does not change any score.
"""
import math

import numpy as np

TAU_UP = 20.0
TAU_DOWN = 20.0


def ordered(rows, idx):
    """Time order within each recorded segment: (trial, segment, start)."""
    return sorted(idx, key=lambda i: (rows[i]['trial'], rows[i]['segment'], rows[i]['start']))


def catch_up(rows, idx, raw, tau_up=TAU_UP, tau_down=TAU_DOWN):
    """Filtered output for windows idx; raw[k] is the tree's estimate for window idx[k]. Returns values in idx order."""
    pos = {i: k for k, i in enumerate(idx)}
    out = np.empty(len(idx)); prev = None; y = 0.0
    for i in ordered(rows, idx):
        u = float(raw[pos[i]]); key = (rows[i]['trial'], rows[i]['segment'])
        if prev is None or prev[0] != key:
            y = u
        else:
            tau = tau_up if u > y else tau_down
            y = u if tau == 0 else y + (1 - math.exp(-(rows[i]['end'] - prev[1]) / tau)) * (u - y)
        out[pos[i]] = y; prev = (key, rows[i]['end'])
    return out


def gate_rest(rows, idx, shown):
    """Copy of shown with the seated-rest windows set to 0 %HRR."""
    out = np.array(shown, dtype=float)
    out[[k for k, i in enumerate(idx) if rows[i]['phase'] == 'rest']] = 0.0
    return out
