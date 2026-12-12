// Screen 2, Your audio (both setups, every session: consent belongs to the person, not the install). Agreeing asks for
// microphone permission; a refusal is reported by the microphone check.
import SwiftUI
import AudioRateCore

struct ConsentStep: View {
    @ObservedObject var flow: FlowModel

    var body: some View {
        let synthetic = flow.session.usesSyntheticReadings
        StepScaffold(flow: flow, step: .consent, title: synthetic ? "Simulated session" : "Your audio", id: "consent",
                     primary: PrimaryAction(title: synthetic ? "Continue" : "I agree", id: "demo.consent.agree") {
            Task { await flow.agree() }
        }) {
            if synthetic {
                Text("This session uses generated breathing and exertion readings. The microphone stays off.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                liveConsent
            }
        }
    }

    @ViewBuilder private var liveConsent: some View {
        Text("This app records your breathing with the microphone.")
            .fixedSize(horizontal: false, vertical: true)
        Text("Once recording starts, it keeps recording if you lock the phone or open another app, until you stop it or 90 minutes pass. A call or another app using the microphone ends it.")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("demo.consent.background")
        Text("While a session runs, the estimate also shows on the lock screen.")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("demo.consent.lockScreen")
        Text("The recording stays on this phone until a team member moves it. Nothing is uploaded.")
            .fixedSize(horizontal: false, vertical: true)
        Text("Next, the phone asks to use the microphone.")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
