# labels/ — RR intervals → %HRR, and the lag fit

> **FR1201R's labels are the ECG-timed targets** (`targets.py`, below). The paragraph that follows is the original plan (arrival-time RR, 1 Hz resampling, lag fit) and is kept for the record.

From a session bundle: `h10_rr.csv` → instantaneous HR → rejection (> ~20 % off the local median; cadence-lock check) → discard the dry-electrode window → resample to 1 Hz → ~10 s smoothing → **%HRR** by Karvonen with the session resting HR and **Tanaka HRmax = 208 − 0.7 × age**. Then the per-participant **lag** between the audio energy envelope (300–3000 Hz RMS, 1 s frames) and the HR series by cross-correlation, constrained to 0–90 s, applied so each 10 s window gets the %HRR it belongs to. Report MAE separately for ramp / steady / recovery downstream.

Never train on raw BPM.

## ECG-timed beats (`ecg_timed.py`, 2026-11-24)

Implements the vault decision *HR labels from the H10 RR stream, ECG as referee* (2026-10-03). RR values arrive in Bluetooth packets stamped 1–3 s after their beats (median 1.6–2.2 s on the November sessions), so arrival times cannot place beats.

1. **ECG clock:** the latency floor of the ECG packets (minimum per 60 s of arrival minus polar time, linear fit) maps the strap clock onto the bundle's elapsed host clock.
2. **R-peaks** come from `eval.check_breathing.r_peaks`.
3. **Chain alignment:** RR values are treated as one continuous beat chain, split only at lost or excluded packets. The chain is tracked onto the R-peaks block by block (40 beats, ±60 ms), with a full re-search when a block loses lock. A single packet of 1–3 beats fits several ECG positions; a run of hundreds does not. `alignment.match_packets` (per packet) is kept for reference; it left 13–32% of values disputed on real sessions.
4. **Beat HR:** missed beats (1.7–2.3× the local median) are split in two; other values more than 20% off the median are dropped.
5. **`window_hr`:** the time-weighted mean HR over a window. It needs at least 90% of the window covered and no gap over 2.5 s.

```sh
python -m labels.ecg_timed /path/to/bundle --out /path/outside/repo   # beats_<segment>.csv + qa.json
python -m unittest labels.test_ecg_timed                               # synthetic checks, no recordings
```

On the eight November sessions, 98–100% of RR beats were timed (88% on one high-HR session, where the ECG detector misses beats). 91–100% of timed beats fall within 15 ms of an R-peak. Window targets match the study labels exactly (P05 and P06 checked). Outputs are participant data: write them outside the repo.

## %HRR targets for FR1201R (`targets.py`, 2026-12-01)

Adds `hr` and `target` (%HRR) to the window table
from `features.windows`: resting HR = median of clean RR heart rates in the seated-rest interval (≥ 60 beats or
refuse), HRmax = 208 − 0.7 × age, window HR = time-weighted ECG-timed beats (`ecg_timed.window_hr`). Ages and any
confirmed resting-HR override come from a local participant-inputs JSON outside the repo.

```sh
python -m labels.targets /path/to/windows --merged /path/to/merged --inputs /path/to/participant_inputs.json --out /path/outside/repo
python -m unittest labels.test_targets          # synthetic RR and beats, no recordings
python -m labels.parity_fr1201r                  # windows + labels against the frozen table (needs the master store)
```

Parity (2026-12-01): 4,110 windows, the same 4,004 labelled; resting HR and HRmax identical for all seven sessions;
window HR and %HRR within 1.1e-9 (floating-point rounding between the ported beat timing and the frozen chain;
163 windows bit-identical). Tolerance 1e-6.
