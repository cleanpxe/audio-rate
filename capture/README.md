# iOS apps

The shared Xcode project contains **AudioRate Demo**, the public prototype, and **AudioRate Capture**, the study's data collection app. For the simulated workout, follow the [prototype setup guide](../docs/demo-setup.md).

## Project layout

- `AudioRateDemo/` contains the prototype's setup, workout, and summary screens. `AudioRateDemoWidgets/` provides its Live Activity. `AudioRateDemoShared/` defines the shared state and zone styles.

- `AudioRateCore/` — Swift package, no iOS-only imports, tested on the Mac: `HostClock` + `AudioAnchor`, `WAVWriter`, `CaptureReadbacks.validate()` (nine hard-stop rules), `SessionMetadata` (**schema 3**), `BundlePaths` (per-role file names), `CSVWriter`, `ImuSummary`, `StrapSummary`, `SessionSetup` (code · role · placement), `ProtocolSequence` (the runbook order as data), `EventLogger`, `Checksums` + `HandoffManifest` (`checksums.sha256`, `ready.json`).
- `AudioRateCapture/` — the iOS 17 SwiftUI app: `SetupView` (participant code, phone role A/B/C, placement, distance, experimenter initials) → `RecordingView` (one **Next: <runbook step>** button, RPE, Knock/Clap/Speech/Note/Abort) · `AudioCapture/` (session config, validation gate, host-time-anchored tap, WAV) · `Motion/MotionLogger` (raw acc + gyr 100 Hz) · `Strap/StrapClient` (Polar H10 via the SDK; seek → tap → ready; RR/ECG/ACC while recording) · `Events/EventMarks` · `SessionBundle` (closes the bundle with checksums + `ready.json`) · `CaptureSession` (one start, one stop, one `metadata.json`).
- `project.yml` — XcodeGen spec. The `.xcodeproj` is generated and git-ignored.

A bundle is `<code>_<date>_<time>/` with `audio_<R>.wav` (native rate, 48 kHz on iPhone 16), `imu_<R>.csv`, `h10_rr.csv`, `h10_ecg.csv`, `h10_acc.csv`, `events.csv` (`host_time_ns,label,note`), `metadata.json`, `checksums.sha256`, `ready.json`. Later, same-day QA adds `qa.json` and the typed sheet (`eval/session_sheet.py`).

### Build

```bash
brew install xcodegen                 # once
capture/generate.sh                   # copies Local.xcconfig.example → Local.xcconfig if missing, runs xcodegen
open capture/AudioRateCapture.xcodeproj
```
Select the **AudioRate Capture** scheme for the study app or **AudioRate Demo** for the prototype. Use an iOS 17 or later Simulator for a signing-free build. To run on a phone, set `DEVELOPMENT_TEAM` and a unique `AUDIORATE_BUNDLE_ID` in the git-ignored `capture/Local.xcconfig`, then select your device in Xcode.

### Test

```bash
swift test --package-path capture/AudioRateCore
python3 -m unittest eval.tests.test_check_capture
```

### Use (a session, or a bench run)

1. **Strap (optional):** wet the electrodes and wear the H10; **Seek H10** → tap it → wait for *ready* and a live HR. Bluetooth on the ThinkPad must be **off** (a connected strap stops advertising).
2. **Setup:** participant code (`TEST` for bench runs, `Pxx` for participants), phone role, placement, distance, your initials. **Start session** runs the readbacks; red = blocked with the fault list.
3. **Record.** Follow the big **Next** button through the runbook: rest → `ref_start` (play `eval/reference.wav` through an **external speaker**, never the MacBook's built-in speakers, which compress the tone steps to ~8 dB (09-29); taped distance, same moment, nobody moving near the phone; 66 s) → **knock** the phone body once, held still → clap → practice → warm-up → stage 1…N (tap **RPE taken** in each) → **Stages done** → bout (**RPE taken** every 5 min) → recovery 2 → end. Knock/Clap/Speech/Note/Abort are always available. **Stop.**
4. **Export:** *Share bundle* (AirDrop to the encrypted drive) or Finder → iPhone → Files → AudioRate Capture → `sessions/`. Delete from the phone afterwards (DMP §2).
5. **Same-day QA on the Mac:**
   `python3 eval/check_capture.py <bundle>` (readbacks, IMU, strap, events, checksums, `ready.json`) ·
   `python3 eval/check_clap.py <bundle>` (test 5) · `python3 eval/check_strap.py <bundle>` (tests 6–8) ·
   `python3 eval/check_qualification.py <bundle>` (tests 3–4 → `qa.json`) ·
   `python3 eval/session_sheet.py <bundle> --set age=… --set tanaka_hrmax=… --ratings ratings.csv` (the paper sheet).
   Generate the reference once with `python3 eval/make_reference.py` (`reference.wav` is git-ignored; `reference.json` is the timeline).
6. Drop the bundle into a dashboard inbox (Ray's `AudioRate-analysis-ui`, *completed sessions* mode) — it imports on `ready.json`.

Polar BLE SDK via Swift Package Manager (declared in `project.yml`): `https://github.com/polarofficial/polar-ble-sdk.git`, `.upToNextMajor(from: "8.3.0")`. Plist: `NSBluetoothAlwaysUsageDescription`, `NSMicrophoneUsageDescription`, `NSMotionUsageDescription`. Background Modes: *Uses Bluetooth LE accessories*, *Audio*.

## Verify a microphone

On Home, open **Verify mic**, choose **Wired** or **AirPods**, and tap
**Start check**. Check the active input name and sample rate, then breathe
normally and watch the live level. Tap **Stop check** or **Done** to release
the microphone. A route change or interruption ends the check.

For an AirPods side test, confirm the input again in Voice Memos before
recording. AudioRate verifies its own active input. The AirPods check uses
the Bluetooth device name reported by iOS, which must include “AirPods”.
Use **Mic pretest and gain sweep** for the existing study-mic level and gain checks. See [paired breath review](../AudioRate-analysis-ui/breath-pair.html)
to align and score the two exported recordings.

**Verify mic** shows a rolling 20-second spectrogram. Leave a quiet gap
before breathing so the breath bands can be compared with the background.
Both mic screens show clipping, peak headroom, and quiet/loud frame levels
from the last second. On adjustable inputs, use **Apply gain** to try a
temporary setting or **Reset to study gain** to restore the pinned value
during the check. The active readback is the gain iOS applied.

In **New session → Session → Microphone**, choose the iPhone microphone,
wired EarPods, or a wired/USB boom. The iPhone choice also asks for the
phone's placement. Checks verify that iOS selected the requested input
before recording.

The AirPods precheck follows the input-gain capability reported by iOS.
If the input supports adjustment, its reset target is the gain at the start
of the check. A fixed-gain input shows its status in place of the slider.
