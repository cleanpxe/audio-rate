// Screen 7, Your counts: after the rest countdown (after rest_end), recording still running. One 15 s round at a time:
// intro with Start, then a large Tap each beat button with the tally and the seconds left (the round marks
// pulse_count when it starts), then − / + around the number, preset from the taps (no keyboard), with Continue and
// Count again. Full setup: two rounds, a third when they are more than one beat apart. Quick setup: one round, or Skip
// (then no bpm is shown). PulseCount's messages block Continue.
import SwiftUI
import AudioRateCore

struct CountsStep: View {
    @ObservedObject var flow: FlowModel

    var body: some View {
        StepScaffold(flow: flow, step: .counts, title: "Your counts", id: "counts", primary: primary,
                     footer: footer) {
            Text(DemoFlow.countRoundTitle(index: flow.countIndex, setup: flow.setup)).font(.title3.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.counts.prompt")
            if flow.needsThird, flow.roundPhase == .intro {
                Text("Your two counts were more than one beat apart. Count once more.")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.counts.thirdPrompt")
            }
            if flow.roundPhase == .intro {
                Text("Find your pulse. Tap the button once for each beat for 15 seconds, or count in your head.")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.counts.intro")
            }
            if flow.roundPhase == .done {
                Text("How many beats did you count in 15 seconds?")
                    .fixedSize(horizontal: false, vertical: true)
                NumberStepper(value: flow.countValue, range: PulseCount.countRange, id: "demo.counts",
                              label: "Beats in 15 seconds") { flow.stepCount(by: $0) }
                Text(DemoFlow.tappedNote(flow.roundTapped))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.counts.tappedNote")
                if let msg = flow.countsMessage {
                    Warning(text: msg).accessibilityIdentifier("demo.counts.message")
                }
            } else {
                CountTimer(id: "demo.counts", token: flow.sessionToken, autoStart: flow.roundAutoStart,
                           onStart: { flow.countRoundStarted() },
                           onDone: { flow.countRoundTimed(token: $0, tally: $1) })
                    .id(flow.roundID)
            }
            Text("The recording is still running. Stay seated and quiet.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: AnyView {
        AnyView(VStack(spacing: 18) {
            if flow.roundPhase == .done {
                Button("Count again") { flow.countAgain() }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("demo.counts.again")
            }
            if DemoFlow.countCanBeSkipped(flow.setup), flow.roundPhase == .intro {
                Button("Skip: I did not count") { flow.skipCount() }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("demo.counts.skip")
                Text("Without a count the app shows no heart-rate estimate. The zone still works.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DemoHoldButton(title: "stop") { flow.stop() }
                .padding(.top, 12)
                .accessibilityIdentifier("demo.counts.stop")
        })
    }

    private var primary: PrimaryAction? {
        flow.roundPhase == .done
            ? PrimaryAction(title: "Continue", enabled: flow.countsMessage == nil, id: "demo.counts.continue") {
                flow.continueCounts()
            }
            : nil
    }
}
