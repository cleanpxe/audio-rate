# model/ — FR1201R, the project's model

A boosted tree on hand-built breathing and spectral inputs, then an output filter, predicting continuous **%HRR** every 5 s from the last 10 s of breath audio. The CNN + GRU on log-mel named in the proposal was **dropped on 2026-12-01 because the sample is too small, and moved to future work**; FR1201R (re-frozen 2026-12-01 with breathing rate relative to rest) is the model the report scores.

- **Inputs (14, causal):** breathing rate minus the session's seated-rest breathing rate; modulation, spectral centroid and 4–8 kHz power relative to the session's seated-rest median; their 45 s fast-fall averages; drops of breathing rate and 4–8 kHz from their 300 s peaks; seconds since that peak; within-session percentile ranks of breathing rate and 4–8 kHz; seconds since the warm-up started (capped at 3600 s). The audio measurements come from `features/hand.py`.
- **Model:** mean imputer → `HistGradientBoostingRegressor` (absolute-error loss, depth 2, 60 iterations, ≥ 5 windows per leaf, seed 0), each participant weighted equally.
- **Output:** catch-up filter with a 20 s rise and 20 s fall; the seated rest is gated to 0 %.
- **Development estimate:** %HRR MAE held out by person (six participants); the figure is not in this repository. The model is sealed for the P01 test in the master store (`derived/frozen-FR1201R/`).

The code was ported here from the master store. Baselines reported beside it: the no-audio protocol clock and phase median (frozen comparators).

## Reproduce

`docs/reproduce-fr1201r.md`: bundles → windows → labels → held-out estimate in three commands.

## Port status

- **Inputs (`fr1201r/inputs.py`, step 3, 2026-12-01):** the 14 inputs from the window table and the `hand.py`
  measurements. `python -m unittest model.fr1201r.test_inputs` (synthetic); `python -m model.fr1201r.parity_inputs`
  gives the frozen input matrix bit for bit (all 4,110 training windows, all 14 inputs).
- **Fit, output filter and evaluation (`fr1201r/fit.py`, `filter.py`, `evaluate.py`, step 4, 2026-12-01):** the tree
  recipe with participant-balanced weights (fitted on one thread so results don't depend on the machine), the 20/20
  catch-up filter and the seated-rest display gate, and the held-out-by-person evaluation.
  `python -m unittest model.fr1201r.test_model` (synthetic); `python -m model.fr1201r.parity_model` reproduces the
  frozen development estimate (every person to 1e-9) and the frozen full-fit raw predictions bit for bit.
  `python -m model.fr1201r.evaluate --data <table outside the repo>` prints the held-out estimate for any window table.
