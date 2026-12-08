# audio-rate

**Acoustic exercise-exertion estimation from breath audio.** UIUC SE 498 (AI-Driven Intelligent Systems), Fall 2026, Prof. Yiwen Dong. Team 3 **Audio Rate**: Jude Welsch · Joshua Jimenez · Ray Chang.

A phone or wired-headset microphone records breathing during cycle-ergometer exercise. Hand-built breathing and spectral measurements feed a small boosted tree (FR1201R) that estimates continuous exertion as %HRR every 5 s from the last 10 s of sound, with a Polar H10 chest strap as the reference for training and scoring.

**This release is code only.** It contains no recordings, no participant data, no fitted model and no result figures. Released features, the data card and results will follow only after the re-identification audit and the instructor's written approval, per the course's ethical-research rules.

## Layout

| Folder | Holds |
|---|---|
| `capture/` | the iOS capture app: native-rate audio, phone motion, Polar H10 ECG / RR / ACC over BLE, event marks, checksummed session bundles |
| `features/` | the window table (`windows.py`) and the audio measurements (`hand.py`) |
| `labels/` | ECG-timed beats (`ecg_timed.py`) and %HRR targets (`targets.py`) |
| `model/fr1201r/` | the 14 inputs, the boosted tree, the output filter, the held-out-by-person evaluation |
| `eval/` | session quality checks (capture readbacks, clap offset, strap coverage and drift, breathing, qualification) |
| `AudioRate-analysis-ui/` | a local, browser-based dashboard for inspecting a session bundle |
| `data/` | the data card template; no data |
| `docs/reproduce-fr1201r.md` | the three commands from session bundles to the held-out estimate |

## Running the checks

Python 3.14 with the packages in `requirements.txt`. From the repo root:

```bash
PYTHONDONTWRITEBYTECODE=1 python -m unittest discover -s . -p "test_*.py"
```

These tests use generated signals only. The `parity_*` scripts compare against the team's private frozen model and skip when it is absent. Reproducing the estimate itself needs the session bundles, which are not public; see `docs/reproduce-fr1201r.md`.

The iOS app builds with Xcode and `xcodegen`; see `capture/README.md`.

## Licence

MIT; see `LICENSE`. Third-party code under `AudioRate-analysis-ui/vendor/` keeps its own licence.
