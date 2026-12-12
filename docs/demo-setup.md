# Run the AudioRate iOS prototype

The public **AudioRateDemo** scheme drives the workout screens with generated readings. The [MP4 walkthrough](media/audio-rate-demo.mp4) is a silent, one-minute recording from iOS Simulator with accelerated timers.

## Build and run

1. Install Xcode with an iOS 17 or later Simulator runtime. In Xcode, open **Settings → Components** to install a runtime if needed.
2. In Terminal, from the repository root, install XcodeGen and generate the project.

   ```bash
   brew install xcodegen
   bash capture/generate.sh
   open capture/AudioRateCapture.xcodeproj
   ```

3. Select the **AudioRateDemo** scheme and an iPhone Simulator, then choose **Product → Run**. Xcode may resolve the shared project's Swift packages on the first build. Simulator builds need no signing team or Apple account.
4. Confirm that **Synthetic demo** appears at the top. Choose **Quick setup** and follow the prompts through the seated rest, workout, and summary. Keep the sample age of `30`. Quick setup also lets you skip the pulse count.

## Run options

- The scheme runs a Debug build with `-demoFake 1` enabled under **Product → Scheme → Edit Scheme → Run → Arguments**. The microphone check and workout both use generated signals.
- Add a separate argument `-demoSpeed 10` to speed up the simulated session and countdowns. This is optional.
- If an app launched directly from the Simulator home screen shows **Model file missing**, rerun from Xcode to pass the scheme's arguments.
- The microphone-driven path requires a separately supplied FR1201R model. The repository includes the simulator flow and its synthetic figures for demonstrating the interface. The walkthrough provides no evidence about live estimation accuracy or hardware behavior.
- For physical-device signing or the separate study capture app, see the [iOS project notes](../capture/README.md).

## Run the shared Swift tests

From the repository root:

```bash
swift test --package-path capture/AudioRateCore
```
