// Screen 5, Find your pulse (full setup only, before recording): two illustrations (BruceBlaus, CC BY-SA 4.0, cropped;
// see ../ATTRIBUTION.md) with their credit line, one 15 s practice
// round with the same Tap each beat button and tally as the counts after the rest, then the same − / + entry preset from
// the taps and "that would be N beats per minute". Nothing from the practice is saved.
import SwiftUI
import AudioRateCore

struct FindPulseStep: View {
    @ObservedObject var flow: FlowModel
    /// The practice entry once a round has ended; nil before.
    @State private var practiceValue: Int?
    @State private var practiceTapped = 0
    /// Changes for "Count again", so the round's view starts fresh.
    @State private var round = 0
    /// While the round runs the picture and instructions are hidden, so the tap button stays on screen.
    @State private var running = false

    var body: some View {
        StepScaffold(flow: flow, step: .findPulse, title: "Find your pulse", id: "pulse",
                     primary: PrimaryAction(title: "Continue", id: "demo.pulse.continue") { flow.continueFromFindPulse() }) {
            if !running {
                Text("Press two fingers lightly on the inside of your wrist, below the thumb, or on the side of your neck.")
                    .fixedSize(horizontal: false, vertical: true)
                PulsePictures()
                Text("Practice once. Tap the button once for each beat, or count in your head. Nothing is recorded yet.")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let value = practiceValue {
                NumberStepper(value: value, range: PulseCount.countRange, id: "demo.pulse",
                              label: "Beats in 15 seconds") { delta in
                    practiceValue = min(PulseCount.countRange.upperBound, max(PulseCount.countRange.lowerBound, value + delta))
                }
                Text(DemoFlow.tappedNote(practiceTapped))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.pulse.tappedNote")
                if let line = rateLine(value) {
                    Text(line).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("demo.pulse.rate")
                }
                Button("Count again") {
                    practiceValue = nil
                    round += 1
                }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("demo.pulse.again")
            } else {
                CountTimer(id: "demo.pulse", token: flow.sessionToken, autoStart: round > 0,
                           onStart: { running = true }) { _, tally in
                    running = false
                    practiceTapped = tally.count
                    practiceValue = tally.preset(in: PulseCount.countRange, fallback: DemoFlow.countStart)
                }
                .id(round)
            }
            if !running {
                Text("Next: sit still for \(DemoFlow.clock(Double(flow.setup.restSeconds))). Recording starts when you continue. After the rest you count your pulse twice, the same way.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let msg = flow.startMessage {
                Warning(text: msg).accessibilityIdentifier("demo.pulse.message")
            }
        }
    }

    /// "That would be N beats per minute." for a count in range, else PulseCount's message. Not saved.
    private func rateLine(_ n: Int) -> String? {
        switch PulseCount.resolve([n]) {
        case .restingHR(let hr): return "That would be \(Int(hr)) beats per minute."
        case .invalid(let m): return m
        case .needThird: return nil
        }
    }
}

/// The two illustrations, each on a white rounded card (the art has a white background), side by side, or stacked at
/// accessibility text sizes; then the credit the licence asks for.
private struct PulsePictures: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        VStack(alignment: .leading, spacing: 6) {
            layout {
                picture("PulseWrist", "Wrist", "Two fingers on the inside of the wrist, below the thumb", id: "wrist",
                        height: stacked ? 200 : 140)
                picture("PulseNeck", "Neck", "Two fingers on the side of the neck, beside the windpipe", id: "neck",
                        height: stacked ? 200 : 140)
            }
            Text("Illustrations: BruceBlaus, CC BY-SA 4.0 (cropped)")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.pulse.credit")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo.pulse.picture")
    }

    private func picture(_ asset: String, _ caption: String, _ label: String, id: String, height: CGFloat) -> some View {
        VStack(spacing: 6) {
            Image(asset)
                .resizable()
                .scaledToFit()
                .padding(8)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel(label)
                .accessibilityIdentifier("demo.pulse.\(id)")
            Text(caption).font(.footnote.bold()).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }
}
