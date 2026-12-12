// Age: entered in the full setup, prefilled from the last session on this phone in the quick setup (editable).
import SwiftUI
import AudioRateCore

struct AgeStep: View {
    @ObservedObject var flow: FlowModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        StepScaffold(flow: flow, step: .age, title: "Age", id: "age",
                     primary: PrimaryAction(title: "Continue", id: "demo.age.continue", busy: true) { continueTapped() }) {
            Text("Your age sets your estimated maximum heart rate (208 − 0.7 × age).")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Age in years", text: $flow.ageText)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .font(.title2)
                .focused($fieldFocused)
                .accessibilityIdentifier("demo.age.field")
                .onChange(of: flow.ageText) { flow.ageEdited() }
            // The slot keeps its height when empty, so Continue does not move when the warning comes or goes.
            Warning(text: flow.ageMessage ?? "Age should be between 10–100.")
                .opacity(flow.ageMessage == nil ? 0 : 1)
                .accessibilityHidden(flow.ageMessage == nil)
                .accessibilityIdentifier("demo.age.message")
            if DemoFlow.step(after: .age, setup: flow.setup) == .rest {
                let duration = DemoFlow.clock(Double(flow.setup.restSeconds))
                Text(flow.session.usesSyntheticReadings
                     ? "Next: a simulated \(duration) rest."
                     : "Next: sit still for \(duration). Recording starts when you continue.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let msg = flow.startMessage {
                Warning(text: msg).accessibilityIdentifier("demo.age.startMessage")
            }
        }
    }

    /// One tap. A valid age: the field gives up the keyboard and the step continues in the same action, so the tap is
    /// not spent only on dismissing the keyboard. An invalid one: the warning shows and the field keeps (or gets) the
    /// focus, so the number can be corrected without tapping the field again.
    private func continueTapped() {
        fieldFocused = DemoFlow.parseAge(flow.ageText).age == nil
        flow.continueFromAge()
    }
}
