// Ready: the plan, then Start workout. Disabled below 5 rest readings with a breathing rate (the model's own rule);
// one more minute of rest is always offered. Recording continues on this screen.
import SwiftUI
import AudioRateCore

struct ReadyStep: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession

    var body: some View {
        StepScaffold(flow: flow, step: .ready, title: "Ready", id: "ready") {
            Text("Start easy. The number lags about 15 seconds behind you. Talking pauses the reading.")
                .fixedSize(horizontal: false, vertical: true)
            Text("You can lock the phone; it keeps recording.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.ready.lock")
            Text("Breathing readings: \(session.usableRestReadings) (5 needed)")
                .accessibilityIdentifier("demo.ready.usable")
            if let hr = session.restingHR {
                Text("Resting heart rate from your counts: \(Int(hr.rounded())) bpm")
                    .accessibilityIdentifier("demo.ready.restingHR")
            } else {
                Text("No pulse count: the estimate in bpm will not be shown.")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.ready.restingHR")
            }
            if flow.showBreathingHint {
                Warning(text: "Breathing not picked up. Move the microphone closer to your mouth.")
                    .accessibilityIdentifier("demo.rest.hint")
            }
            if !flow.canStartWorkout {
                Warning(text: "Not enough breathing readings yet. Rest one more minute and breathe normally.")
                    .accessibilityIdentifier("demo.ready.notEnough")
            }
            if let msg = flow.flowMessage {
                Warning(text: msg).accessibilityIdentifier("demo.ready.message")
            }
            BusyWideButton(title: "Start workout", enabled: flow.canStartWorkout) { flow.startWorkout() }
                .accessibilityIdentifier("demo.ready.start")
            Button("Rest one more minute") { flow.oneMoreMinute() }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("demo.ready.more")
            Spacer(minLength: 24)
            DemoHoldButton(title: "stop") { flow.stop() }
                .accessibilityIdentifier("demo.ready.stop")
        }
    }
}
