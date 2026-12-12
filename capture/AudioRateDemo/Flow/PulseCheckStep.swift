// Screen 10, Pulse check (full setup, optional, right after the stop). The recording has already stopped. A 15 s round
// with the Tap each beat button and tally, then − / + (no keyboard) preset from the taps, or Skip. Shows the counted
// rate (count × 4) beside the last estimated bpm, labelled as a rough check.
import SwiftUI
import AudioRateCore

struct PulseCheckStep: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession

    var body: some View {
        StepScaffold(flow: flow, step: .pulseCheck, title: "Pulse check", id: "check", primary: primary,
                     footer: AnyView(Button("Skip") { flow.skipPulseCheck() }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("demo.check.skip"))) {
            Text("Optional. Count your pulse for 15 seconds now: tap once for each beat, or count in your head.")
                .fixedSize(horizontal: false, vertical: true)
            Text("The recording has stopped.")
                .font(.footnote).foregroundStyle(.secondary)
            CountTimer(id: "demo.check", token: flow.sessionToken) { flow.pulseCheckTimed(token: $0, tally: $1) }
            if flow.pulseCheckTimerDone {
                NumberStepper(value: flow.pulseCheckValue, range: DemoFlow.pulseCheckRange, id: "demo.check",
                              label: "Beats in 15 seconds") { flow.stepPulseCheck(by: $0) }
                Text(DemoFlow.tappedNote(flow.pulseCheckTapped))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.check.tappedNote")
                comparison
            }
        }
    }

    private var primary: PrimaryAction? {
        flow.pulseCheckTimerDone
            ? PrimaryAction(title: "Continue", id: "demo.check.continue") { flow.savePulseCheck() }
            : nil
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("You counted: \(DemoFlow.pulseCheckBpm(flow.pulseCheckValue)) bpm")
                .font(.title3.bold())
                .accessibilityIdentifier("demo.check.counted")
            Text(flow.estimatedBpmNow.map { "Last estimate: about \($0) bpm" } ?? "Last estimate: none")
                .font(.title3)
                .accessibilityIdentifier("demo.check.estimate")
            Text("A rough check only: heart rate falls quickly once you stop.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.check.note")
        }
    }
}
