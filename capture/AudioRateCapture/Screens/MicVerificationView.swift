import AVFoundation
import Combine
import SwiftUI

struct MicVerificationView: View {
    @StateObject private var pretest = MicPretest()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var input = MicPretest.Input.wired
    @State private var permissionTask: Task<Void, Never>?
    @State private var permissionDenied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    inputCard
                    if pretest.isRunning {
                        levelCard
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Quality checks").font(.headline)
                            MicQualityChecks(stats: pretest.liveStats)
                        }
                        .padding(16)
                        .background(CaptureStyle.card, in: RoundedRectangle(cornerRadius: CaptureStyle.radius))
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Precheck gain").font(.headline)
                            MicGainControls(pretest: pretest)
                        }
                        .padding(16)
                        .background(CaptureStyle.card, in: RoundedRectangle(cornerRadius: CaptureStyle.radius))
                    }
                    if input == .airPods {
                        Text("This checks the input AudioRate is using. Select and verify AirPods in Voice Memos before recording your side test.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .background(CaptureStyle.background)
            .navigationTitle("Verify mic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { stop(); dismiss() }
                }
            }
        }
        .tint(CaptureStyle.accent)
        .onDisappear(perform: stop)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            pretest.checkRoute()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { notice in
            if notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                pretest.interrupted()
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Expected input").font(.headline)
            Picker("Expected input", selection: $input) {
                ForEach(MicPretest.Input.allCases) { option in Text(option.rawValue).tag(option) }
            }
            .pickerStyle(.segmented)
            .disabled(pretest.isRunning || permissionTask != nil)
            .onChange(of: input) { _, _ in
                pretest.stop()
                permissionDenied = false
            }

            if pretest.isRunning {
                Label("\(input.rawValue) input active", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                LabeledContent("Microphone", value: pretest.portName)
                LabeledContent("Input sample rate", value: "\(Int(pretest.sampleRate)) Hz")
                if input == .airPods {
                    LabeledContent("Bluetooth audio", value: pretest.highQualityBluetooth ? "High quality" : "Hands-free")
                }
            } else if permissionDenied {
                Label("Allow AudioRate to use the microphone in Settings.", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
            } else if case .failed(let message) = pretest.phase {
                Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
            }

            Button {
                if pretest.isRunning { stop() } else { start() }
            } label: {
                Text(pretest.isRunning ? "Stop check" : "Start check")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            .disabled(permissionTask != nil)
        }
        .padding(16)
        .background(CaptureStyle.card, in: RoundedRectangle(cornerRadius: CaptureStyle.radius))
    }

    private var levelCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Live input", systemImage: "waveform")
                .font(.headline)
                .foregroundStyle(CaptureStyle.accent)
            MicPeakMeter(stats: pretest.liveStats, accent: CaptureStyle.accent)
            if let feed = pretest.spectrumFeed {
                MicSpectrogram(feed: feed).id(ObjectIdentifier(feed))
            }
            Text("Leave a quiet gap, then take a few normal breaths. Look for repeating bands above the background.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: CaptureStyle.radius)
                .fill(CaptureStyle.card)
                .overlay {
                    RoundedRectangle(cornerRadius: CaptureStyle.radius)
                        .fill(LinearGradient(colors: [CaptureStyle.accent.opacity(0.15), .clear],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
    }

    private func start() {
        permissionDenied = false
        permissionTask = Task { @MainActor in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }
            permissionTask = nil
            if granted {
                pretest.start(expectedInput: input)
            } else {
                permissionDenied = true
            }
        }
    }

    private func stop() {
        permissionTask?.cancel()
        permissionTask = nil
        pretest.stop()
    }
}

private struct MicSpectrogram: View {
    let feed: LiveFeed
    @StateObject private var graphs = LiveGraphsModel()

    var body: some View {
        AudioSpectrogramView(image: graphs.spectrogram, maxHz: graphs.maxHz)
            .onAppear { graphs.start(feed: feed) }
            .onDisappear { graphs.stop() }
    }
}
