![Audio Rate: exercise effort from breathing audio. A waveform of breaths grows faster and louder as effort rises.](docs/media/audio-rate-banner.png)

# Audio Rate: Exercise Effort from Breathing Audio

**Acoustic exercise-exertion estimation from breath audio.** UIUC SE 498 (AI-Driven Intelligent Systems), Fall 2026, Prof. Yiwen Dong. Team 3 **Audio Rate**: Jude Welsch · Joshua Jimenez · Ray Chang.

A phone or wired-headset microphone records breathing during cycle-ergometer exercise. Hand-built breathing and spectral measurements feed a small boosted tree (FR1201R) that estimates continuous exertion as %HRR every 5 s from the last 10 s of sound, with a Polar H10 chest strap as the reference for training and scoring.

The public release includes source code, synthetic test fixtures, and a simulated prototype walkthrough. Participant recordings and data, fitted model weights, and study results remain private.

## iOS prototype

AudioRate Demo walks through setup, a simulated workout with exertion zones, and a post-workout summary. The public Xcode scheme starts in synthetic mode and works without a microphone, chest strap, or model file. See the [prototype setup guide](docs/demo-setup.md) or [download the MP4 walkthrough](docs/media/audio-rate-demo.mp4).

## Layout

| Folder | Holds |
|---|---|
| `capture/` | the iOS prototype, its Live Activity extension, the iOS study capture app, and their shared Swift package |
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

See the [iOS build and test instructions](capture/README.md).

## Licence

The project code is [MIT licensed](LICENSE). Vendored code keeps its own licence. The pulse illustrations have [separate attribution and licensing](capture/AudioRateDemo/ATTRIBUTION.md).
