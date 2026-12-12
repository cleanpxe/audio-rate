// Seated rest: recording, countdown, the instruction, level and usable breathing readings. Hands off: nothing to tap or
// count here; the pulse is counted on the next screen, after the countdown (and after rest_end).
import SwiftUI
import AudioRateCore

struct RestStep: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession

    /// The share of the rest that has passed, 0…1.
    private var share: CGFloat {
        flow.restTargetS > 0 ? CGFloat(max(0, min(1, flow.restS / Double(flow.restTargetS)))) : 0
    }

    var body: some View {
        StepScaffold(flow: flow, step: .rest, title: "Sit and breathe", id: "rest") {
            // The countdown inside a ring that fills as the rest passes.
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 10)
                Circle().trim(from: 0, to: share)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.3), value: share)
                Text(DemoFlow.countdown(restS: flow.restTargetS, elapsedS: flow.restS))
                    .font(.system(size: 56, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(1).padding(24)
                    .accessibilityIdentifier("demo.rest.countdown")
            }
            .frame(width: 220, height: 220)
            .frame(maxWidth: .infinity)
            Text("Sit still and breathe normally. Please don't talk.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.rest.instruction")
            LevelMeter(dbfs: Double(session.levelDbfs)).accessibilityIdentifier("demo.rest.level")
            Text("Breathing readings: \(session.usableRestReadings) (5 needed)")
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                .accessibilityIdentifier("demo.rest.usable")
            if flow.showBreathingHint {
                Warning(text: "Breathing not picked up. Move the microphone closer to your mouth.")
                    .accessibilityIdentifier("demo.rest.hint")
            }
            Spacer(minLength: 24)
            DemoHoldButton(title: "stop") { flow.stop() }
                .accessibilityIdentifier("demo.rest.stop")
        }
    }
}
