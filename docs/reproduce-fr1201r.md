# Reproduce FR1201R from session bundles

Three commands take the merged session bundles to the development estimate: mean absolute error in %HRR, held out by
person (six people, seven sessions). Result figures are not in this repository. Each command's output is checked against the frozen master-store model by a parity script.

## What is and isn't in this repo

| In the repo | Not in the repo (participant data, kept in the master store) |
|---|---|
| The code: `features/windows.py`, `features/hand.py`, `labels/targets.py`, `labels/ecg_timed.py`, `model/fr1201r/` | The merged session bundles (`merged/Pxx_YYYY-MM-DD_Combined/`): audio, ECG, RR, IMU |
| Synthetic tests (generated signals, no recordings) | The participant-inputs file: ages and two confirmed resting-HR values |
| Parity scripts that compare against the frozen model and skip when the master store is absent | Every table the commands write (windows, labels, predictions) |

Every command refuses an output folder inside the repo.

## Setup

Python 3.14 with numpy, scipy, scikit-learn 1.8 and threadpoolctl (the master store's `.venv-analysis` has them).
Run from the repo root with `PYTHONDONTWRITEBYTECODE=1`.

The participant-inputs file (JSON, outside the repo) holds each participant's age and the confirmed resting HR for the
two sessions whose automatic rest value was reviewed and replaced:

```json
{"participants": {"P02": {"age": <years>}, "...": {}},
 "rest_overrides": {"P03_2026-11-15_Combined": <bpm>, "P07_2026-11-18_Combined": <bpm>}}
```

The two override values come from the master store's review files (listed in `labels/parity_fr1201r.py`,
`CONFIRMED_REST`).

## The chain

```sh
M=~/AudioRate-master/merged; OUT=/path/outside/repo
S="P02_2026-10-14_Combined P03_2026-10-14_Combined P03_2026-11-15_Combined P04_2026-11-11_Combined
   P05_2026-11-15_Combined P06_2026-11-18_Combined P07_2026-11-18_Combined"

# 1. Windows and audio measurements (10 s windows every 5 s, masks, seated rest, 6 measurements per window)
python -m features.windows $(for s in $S; do echo "$M/$s"; done) --out "$OUT/windows"

# 2. ECG-timed %HRR labels (rest HR, Tanaka HRmax, window HR); writes a complete table
python -m labels.targets "$OUT/windows" --merged "$M" --inputs "$OUT/participant_inputs.json" --out "$OUT/table"

# 3. The 14 inputs, the tree, the 20/20 filter, held out by person
python -m model.fr1201r.evaluate --data "$OUT/table"
```

Step 3 prints each person's held-out error and the mean:

```
held out by person, 20/20 filter: {'P02': <MAE>, 'P03': <MAE>, ...}
mean MAE <value>; selection score <value>
```

## Checks

| Command | Checks |
|---|---|
| `python -m unittest discover -s . -p "test_*.py"` | All synthetic tests |
| `python -m features.parity_fr1201r` | Step 1: windows and audio measurements identical to the frozen table |
| `python -m labels.parity_fr1201r` | Step 2: resting HR, HRmax and labels equal to the frozen table (within 1.1e-9) |
| `python -m model.fr1201r.parity_inputs` | The 14 inputs bit-identical to the frozen input builder |
| `python -m model.fr1201r.parity_model` | Step 3: per-person held-out error equal to the frozen spec; full-fit predictions bit-identical |

## What this does not cover

- **The sealed P01 test.** It runs from the frozen master-store folder (`derived/frozen-FR1201R/`), which reads this
  repo's modules from a separate checkout pinned at `333ebe2`. Nothing here can change it.
- **The no-audio baselines** (protocol clock, phase median). They are frozen in the master store
  (`derived/baselines-2026-11-24/`) and reported beside FR1201R.
- **The held-out figure is a development estimate.** Breathing rate relative to rest was chosen among 20 candidates on the same six
  people, so it is slightly optimistic; the sealed P01 result is the unbiased one.
