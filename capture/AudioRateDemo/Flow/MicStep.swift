// Microphone: pick EarPods or the iPhone mic, watch the level while positioning it, then run the capture app's
// readbacks. A Bluetooth route, an unsupported rate or any readback fault shows a plain message and Continue stays off.
import SwiftUI
import AudioRateCore

struct MicStep: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession

    var body: some View {
        StepScaffold(flow: flow, step: .microphone, title: "Microphone", id: "mic",
                     primary: PrimaryAction(title: "Continue", enabled: flow.canContinueFromMic, id: "demo.mic.continue") {
                         flow.continueFromMic()
                     }) {
            Text("Plug in wired EarPods and clip the mic at your collar, or use the iPhone microphone. Bluetooth microphones are not used.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                choice(.earPods, "Wired EarPods", id: "earpods")
                choice(.iPhone, "iPhone microphone", id: "iphone")
            }
            LevelMeter(dbfs: flow.micLevel).accessibilityIdentifier("demo.mic.level")
            if let note = flow.previewNote {
                Text(note).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("demo.mic.preview")
            }
            BusyWideButton(title: flow.micChecking ? "Checking…" : "Check microphone", busy: flow.micChecking) {
                await flow.checkMic()
            }
            .accessibilityIdentifier("demo.mic.check")
            if let msg = flow.micMessage {
                Warning(text: msg).accessibilityIdentifier("demo.mic.message")
            }
            if flow.canContinueFromMic, let d = session.micDescription {
                Label("Ready: \(d)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityIdentifier("demo.mic.status")
            }
        }
        .onAppear { flow.micAppeared() }
        .onChange(of: flow.micChoice) { flow.micChanged() }
    }

    private func choice(_ mic: SessionMicrophone, _ title: String, id: String) -> some View {
        Button { flow.micChoice = mic } label: {
            Text(title).frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .tint(flow.micChoice == mic ? .accentColor : .secondary)
        .accessibilityIdentifier("demo.mic.\(id)")
        .accessibilityAddTraits(flow.micChoice == mic ? .isSelected : [])
    }
}
