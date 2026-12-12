// AudioRate Demo: a strap-free app that shows FR1201R's %HRR live from the microphone. The screen stays awake while
// recording and the app is in front. A recording session goes on when the app leaves the screen or the phone is
// locked (background mode `audio`), until the person stops it or 90 minutes have passed (DemoFlow.shouldAutoStop).
import SwiftUI
import UIKit
import AudioRateCore

@main
struct DemoApp: App {
    @StateObject private var flow = FlowModel()
    @Environment(\.scenePhase) private var scenePhase

    init() { CoachTips.resetIfAsked() }

    var body: some Scene {
        WindowGroup {
            RootView(flow: flow, session: flow.session)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: flow.backgrounded()
            case .active: flow.returned()
            default: break
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession

    var body: some View {
        Group {
            if flow.modelMissing {
                ModelMissingScreen()
            } else {
                switch flow.screen {
                case .chooser: ChooserScreen(flow: flow)
                case .step(.welcome): WelcomeStep(flow: flow)
                case .step(.consent): ConsentStep(flow: flow)
                case .step(.microphone): MicStep(flow: flow, session: session)
                case .step(.age): AgeStep(flow: flow)
                case .step(.findPulse): FindPulseStep(flow: flow)
                case .step(.rest): RestStep(flow: flow, session: session)
                case .step(.counts): CountsStep(flow: flow)
                case .step(.ready): ReadyStep(flow: flow, session: session)
                case .step(.workout): LiveScreen(flow: flow, session: session)
                case .step(.pulseCheck): PulseCheckStep(flow: flow, session: session)
                case .step(.summary): SummaryScreen(flow: flow, session: session)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if session.usesSyntheticReadings {
                Text("Synthetic demo")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
            }
        }
        .animation(.default, value: flow.screen)
    }
}
