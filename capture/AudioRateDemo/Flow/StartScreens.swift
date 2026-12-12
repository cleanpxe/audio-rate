// The screens around the steps: the setup chooser (first screen in both setups) and model missing.
import SwiftUI
import AudioRateCore

struct ChooserScreen: View {
    @ObservedObject var flow: FlowModel

    var body: some View {
        StepPage(title: "AudioRate Demo", id: "chooser") {
            Text("Estimates how hard your heart is working from the sound of your breathing.")
            option("Full setup", caption: "First time. A 3-minute seated rest.", id: "full") { flow.choose(.full) }
            option("Quick setup", caption: "You have done the full setup before. A 1-minute seated rest. The model was built with a 3-minute rest, so a 1-minute rest is less tested.", id: "quick") {
                flow.choose(.quick)
            }
        }
    }

    /// One choice per card: the caption sits inside its own card under its button, as plain text, so it reads as that
    /// button's description and never as a third control.
    private func option(_ title: String, caption: String, id: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WideButton(title: title, action: action)
                .accessibilityIdentifier("demo.chooser.\(id)")
                .accessibilityHint(caption)
            Label(caption, systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.chooser.\(id)Caption")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.12)))
    }
}

struct ModelMissingScreen: View {
    var body: some View {
        StepPage(title: "Model file missing", id: "model") {
            Text("Run the AudioRateDemo scheme from Xcode with its default Debug launch arguments to try the synthetic demo.")
        }
    }
}
