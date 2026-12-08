# features/ — the frozen front end

> **FR1201R does not use the log-mel front end below.** It reads the window table and the `hand.py` measurements (next section). The log-mel front end stays for the future-work CNN + GRU and on-device inference (open question 5 of the port plan).

Log-mel front end shared byte-for-byte by the app (Swift/Accelerate or the Core ML preprocessing path) and the training pipeline (Python): **16 kHz · 25 ms Hann · 10 ms hop · 64 mel bands · log(max(S, ε)) with fixed ε · 10 s window / 5 s hop · normalisation = offset so the calibration tone lands at a fixed reference level.** Never per-clip mean-variance.

Deliverables: the reference Python implementation, the Swift port, a fixed test WAV (synthetic, not a participant recording) and the **parity test** comparing the two numerically. Front-end mismatch across phones is a silent domain shift — this folder is where that is prevented.

## Window table for FR1201R (`windows.py`, 2026-12-01)

A merged session bundle becomes the 10 s / 5 s-hop
window table FR1201R is trained and scored on: phases from the effective events (restart tap-throughs dropped), masks
around rating, speech, note, clap and knock marks (−5 to +15 s), the seated-rest windows (last 180 s of rest), clipping
statistics, and the six audio measurements from `hand.py`. Labels are added in port step 2.

```sh
python -m features.windows /path/to/merged/Pxx_YYYY-MM-DD_Combined --out /path/outside/repo   # windows.json, features.npz, sessions.json
python -m unittest features.test_windows                                                    # synthetic bundle, no recordings
python -m features.parity_fr1201r                                                           # identical to the frozen table (needs the master store)
```

Parity (2026-12-01): all 4,110 windows of the seven training sessions identical in every field, audio measurements
identical (max difference 0). Outputs are participant data: the CLI refuses an output folder inside the repo.
