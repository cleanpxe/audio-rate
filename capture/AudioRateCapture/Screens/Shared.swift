import SwiftUI
import UIKit
import AudioRateCore

/// The strap's whole life in one place: seek → found list → connecting → ready (live HR, contact, battery).
struct StrapPanel: View {
    @ObservedObject var vm: CaptureViewModel
    var allowSkip = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch vm.strapState {
            case .idle, .failed:
                Button { vm.seekStrap() } label: {
                    Label("Seek H10", systemImage: "dot.radiowaves.left.and.right").frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.bordered)
                if case .failed(let why) = vm.strapState { Text(why).font(.caption).foregroundStyle(.red) }
                if allowSkip && vm.isTestSession {
                    Button("Skip the strap (TEST only)") { vm.skipStrap() }.font(.callout)
                }
            case .seeking:
                HStack { ProgressView(); Text("Seeking Polar H10…").foregroundStyle(.secondary); Spacer()
                         Button("Stop") { vm.stopSeekingStrap() }.buttonStyle(.bordered).controlSize(.small) }
                ForEach(vm.foundStraps) { strap in
                    Button { vm.connectStrap(id: strap.id) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(strap.name).font(.callout)
                                Text(strap.id == vm.lastStrapId ? "ID \(strap.id) · used before" : "ID \(strap.id)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(strap.rssi) dBm").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if vm.foundStraps.isEmpty {
                    Text("Wear the strap with wet electrodes; the H10 sleeps off the body. Other Bluetooth clients (ThinkPad) must be off.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .connecting, .connected:
                HStack { ProgressView(); Text(vm.strapState == .connecting ? "Connecting…" : "Connected, " + vm.strapWaiting).foregroundStyle(.secondary) }
                if vm.strapState == .connected {
                    Text("If this does not clear in ~10 s: \(StrapReadiness.likelyCause).").font(.caption).foregroundStyle(.secondary)
                }
            case .ready:
                HStack(alignment: .firstTextBaseline) {
                    Text(vm.strapHR.map { "\($0) bpm" } ?? "— bpm").font(.title3.monospaced().weight(.semibold))
                    Text(vm.strapSignalGood ? "RR ✓" : "no RR yet").foregroundStyle(vm.strapSignalGood ? .green : .orange)
                    Spacer()
                    if let b = vm.strapBattery { Text("\(b) %").foregroundStyle(.secondary) }
                }
                if !vm.strapSignalGood {
                    Text("Waiting for RR intervals (a few seconds after the strap goes on). If none arrive: wet the electrodes and fit the strap snugly.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let flag = vm.strapContactFlag {
                    Text("H10 contact flag: \(flag ? "on" : "off") — informational; this strap reports it inconsistently.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                HStack {
                    Text(vm.lastStrapId.map { "Polar H10 \($0)" } ?? "Polar H10").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Disconnect") { vm.disconnectStrap() }.font(.caption)
                }
            }
            if let e = vm.strapError { Text(e).font(.caption).foregroundStyle(.red) }
        }
    }
}

/// Readbacks: one line when fine; the full table on demand or when something failed.
struct ReadbacksTable: View {
    let r: CaptureReadbacks
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            line("Session rate", "\(Int(r.sessionSampleRate)) Hz"); line("Input node rate", "\(Int(r.inputNodeSampleRate)) Hz")
            line("Route", "\(r.routePortType) · \(r.routePortName)")
            line("Mode", r.mode.replacingOccurrences(of: "AVAudioSessionMode", with: ""))
            line("Category", r.category.replacingOccurrences(of: "AVAudioSessionCategory", with: ""))
            line("Voice processing", r.voiceProcessingEnabled ? "ON" : "off")
            line("Echo-cancelled input", r.echoCancelledInputEnabled ? "ON" : "off")
            line("Mic mode", r.microphoneMode)
            line("Input gain", String(format: "%.2f%@", r.inputGain, r.inputGainSettable ? " (settable)" : ""))
            line("Device", "\(r.deviceModel) · iOS \(r.systemVersion)")
            if let m = r.motion { line("IMU", "acc \(m.accelerometerAvailable ? "✓" : "✗") · gyr \(m.gyroAvailable ? "✓" : "✗") · \(Int(m.requestedHz)) Hz") }
        }
        .font(.caption)
    }
    private func line(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).multilineTextAlignment(.trailing) }
    }
    static func oneLine(_ r: CaptureReadbacks) -> String {
        let route = r.routePortType == "MicrophoneBuiltIn" ? "built-in mic" : r.routePortType == "MicrophoneWired" ? "wired mic" : r.routePortType
        return "\(Int(r.sessionSampleRate / 1000)) kHz · \(r.mode.replacingOccurrences(of: "AVAudioSessionMode", with: "").lowercased()) · \(route)"
    }
}

/// The system share sheet; reports whether the user completed a share (AirDrop, Files…).
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onComplete: (Bool) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in onComplete(completed) }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

enum Fmt {
    static func mmss(_ s: Double) -> String { let t = max(0, Int(s.rounded())); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60) }
    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    static func when(_ b: BundleSummary) -> String {
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        if let d = b.createdAt { return d.formatted(style) }
        let stamp = String(b.folder.drop { $0 != "_" }.dropFirst())          // yyyy-MM-dd_HHmmss from the folder name
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HHmmss"
        return f.date(from: stamp)?.formatted(style) ?? stamp.replacingOccurrences(of: "_", with: " ")
    }
}

enum CaptureStyle {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.40, green: 0.82, blue: 0.96, alpha: 1)
            : UIColor(red: 0.01, green: 0.36, blue: 0.53, alpha: 1)
    })
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let radius: CGFloat = 22
    static let sessionGradient = LinearGradient(
        colors: [Color(red: 0.00, green: 0.39, blue: 0.56), Color(red: 0.03, green: 0.13, blue: 0.20)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
