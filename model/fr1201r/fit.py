"""The FR1201R tree.

Port of the frozen master-store recipe (`run_study.weights`, the model built in `refreeze-fr1201r-2026-12-01/fit_fr1201r.py`):
mean imputer, then a histogram gradient-boosted tree with absolute-error loss, depth 2, 60 iterations, at least 5 windows
per leaf, no early stopping, seed 0. Each participant counts equally. Fitting runs on one thread so the result does not
depend on the machine's core count (`python -m model.fr1201r.parity_model` checks it against the frozen predictions).
"""
import numpy as np
from sklearn.ensemble import HistGradientBoostingRegressor
from sklearn.impute import SimpleImputer
from sklearn.pipeline import make_pipeline
from threadpoolctl import threadpool_limits

RECIPE = dict(loss='absolute_error', max_depth=2, max_iter=60, min_samples_leaf=5, early_stopping=False, random_state=0)


def make_model():
    return make_pipeline(SimpleImputer(keep_empty_features=True), HistGradientBoostingRegressor(**RECIPE))


def weights(rows, idx):
    """Sample weights for the windows idx: n / (people x that person's window count), so each person sums to n / people."""
    subj = np.array([rows[i]['subject'] for i in idx])
    counts = {s: (subj == s).sum() for s in set(subj)}
    return np.array([len(idx) / (len(counts) * counts[s]) for s in subj])


def fit(X, y, rows, idx):
    """Fit the FR1201R pipeline on windows idx (rows of X, entries of y)."""
    idx = np.asarray(idx); m = make_model()
    with threadpool_limits(1):
        m.fit(X[idx], y[idx], histgradientboostingregressor__sample_weight=weights(rows, list(idx)))
    return m
