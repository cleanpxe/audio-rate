// Screen 1, What this is (full setup only): three lines, then Continue. Wording is a draft for the team to approve.
import SwiftUI
import AudioRateCore

struct WelcomeStep: View {
    @ObservedObject var flow: FlowModel

    var body: some View {
        StepScaffold(flow: flow, step: .welcome, title: "What this is", id: "welcome",
                     primary: PrimaryAction(title: "Continue", id: "demo.welcome.continue") { flow.continueFromWelcome() }) {
            line("waveform", "It listens to your breathing.", id: "listens")
            line("heart", "It estimates how hard your heart is working.", id: "estimates")
            line("person.3", "AudioRate is a class prototype.", id: "prototype")
            Text("You will need about 6 minutes before the workout, and a quiet place to sit.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.welcome.time")
        }
    }

    private func line(_ symbol: String, _ text: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.tint).font(.title3).frame(width: 36)
            Text(text).font(.title3).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("demo.welcome.\(id)")
    }
}
