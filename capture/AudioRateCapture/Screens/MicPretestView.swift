import SwiftUI
import UIKit
import AudioRateCore

/// Home › Mic pretest: the route, a live level and rails meter, and the gain sweep that picks this mic's pinned
/// gain (MicGain). Nothing is recorded or saved; "Copy result" puts the numbers on the clipboard for the vault.
struct MicPretestView: View {
    @StateObject private var t = MicPretest()
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                routeSection
                if t.isRunning {
                    Section("Live input") { MicPeakMeter(stats: t.liveStats) }
                    Section("Quality checks") { MicQualityChecks(stats: t.liveStats) }
                    Section("Precheck gain") { MicGainControls(pretest: t) }
                }
                if t.isRunning && t.gainSettable { sweepSection }
                if !t.steps.isEmpty { resultsSection }
                Section {
                    Text("Nothing is recorded or saved. Worn mic: breathe as hard as in stage 4. Still-mic qualification is a separate step.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Mic pretest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { t.stop(); dismiss() } } }
            .onAppear { t.start() }
            .onDisappear { t.stop() }
        }
    }

    private var routeSection: some View {
        Section("Route") {
            row("Mic", t.portName)
            row("Port", t.portType)
            row("Sample rate", t.sampleRate > 0 ? "\(Int(t.sampleRate)) Hz" : "—")
            if case .failed(let msg) = t.phase { Text(msg).font(.callout).foregroundStyle(.red) }
        }
    }

    private var sweepSection: some View {
        Section {
            switch t.phase {
            case .sweeping(let g, let left, let settling):
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: "Gain %.2f", g)).font(.headline)
                    Text(settling ? "settling…" : "BREATHE HARD — \(left) s").font(.title3.weight(.semibold)).foregroundStyle(settling ? Color.secondary : Color.orange)
                    Text("step \((PretestAdvice.sweepGains.firstIndex(of: g) ?? 0) + 1) of \(PretestAdvice.sweepGains.count)").font(.caption).foregroundStyle(.secondary)
                }
                Button("Cancel sweep", role: .destructive) { t.cancelSweep() }
            default:
                Button { t.runSweep() } label: {
                    Label("Run gain sweep", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!t.isRunning)
            }
        } header: {
            Text("Gain sweep")
        } footer: {
            Text("Gains \(PretestAdvice.sweepGains.map { String(format: "%.2f", $0) }.joined(separator: " · ")), \(Int(PretestAdvice.stepSeconds)) s each. Recommends the highest gain with no samples on the rails and peak ≤ \(Int(PretestAdvice.headroomDbfs)) dBFS.")
        }
    }

    private var resultsSection: some View {
        Section("Results") {
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow { Text("gain"); Text("peak"); Text("breath"); Text("floor"); Text("rails") }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(t.steps.enumerated()), id: \.offset) { _, s in
                    GridRow {
                        Text(String(format: "%.2f", s.gain))
                        Text(String(format: "%.1f", s.peakDbfs))
                        Text(String(format: "%.1f", s.breathDbfs))
                        Text(String(format: "%.1f", s.floorDbfs))
                        Text(s.railSamples == 0 ? "0" : String(format: "%d (%.2f%%)", s.railSamples, s.railPercent))
                            .foregroundStyle(s.railSamples > 0 ? .red : .primary)
                    }
                    .font(.system(.callout, design: .monospaced))
                }
            }
            switch t.recommendation {
            case .gain(let g)?:
                Text(String(format: "Recommended pinned gain: %.2f", g)).font(.headline).foregroundStyle(.green)
            case .none(let reason)?:
                Text(reason.rawValue).font(.callout).foregroundStyle(.orange)
            case nil:
                EmptyView()
            }
            if let text = t.summaryText() {
                Button(copied ? "Copied" : "Copy result") { UIPasteboard.general.string = text; copied = true }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
    }
}

struct MicPeakMeter: View {
    let stats: PretestStats?
    var accent: Color = .accentColor

    var body: some View {
        let peak = stats?.peakDbfs ?? -120
        let color: Color = if (stats?.railSamples ?? 0) > 0 {
            .red
        } else if peak > PretestAdvice.headroomDbfs {
            .orange
        } else {
            accent
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((stats?.samples ?? 0) > 0 ? String(format: "%.1f", peak) : "—")
                    .font(.system(.largeTitle, weight: .light)).monospacedDigit()
                Text("dBFS peak").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            ProgressView(value: max(0, min(1, (peak + 80) / 80)))
                .tint(color)
                .accessibilityLabel("Microphone input level")
        }
    }
}

struct MicQualityChecks: View {
    let stats: PretestStats?

    var body: some View {
        if let stats, stats.samples == 0 {
            Label("No samples received", systemImage: "exclamationmark.circle")
                .foregroundStyle(.orange)
        } else if let stats, Double(stats.samples) >= stats.sampleRate * 0.5 {
            let signalPresent = stats.peakDbfs > -120
            let headroomOK = stats.peakDbfs <= PretestAdvice.headroomDbfs
            LabeledContent("Signal") {
                status(signalPresent ? "Detected" : "Silent", ok: signalPresent, warning: .orange)
            }
            LabeledContent("Clipping") {
                status(stats.railSamples == 0 ? "No clipped samples" : "\(stats.railSamples) clipped samples",
                       ok: stats.railSamples == 0, warning: .red)
            }
            if signalPresent {
                LabeledContent("Peak headroom") {
                    status(String(format: "%.1f dB below full scale", -stats.peakDbfs),
                           ok: headroomOK, warning: .orange)
                }
                LabeledContent("Quiet level (P05)", value: String(format: "%.1f dBFS", stats.floorDbfs))
                LabeledContent("Loud level (P95)", value: String(format: "%.1f dBFS", stats.breathDbfs))
                Text("Levels use 100 ms frames from the last second. Aim for at least \(Int(-PretestAdvice.headroomDbfs)) dB of peak headroom.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text("Collecting audio…").foregroundStyle(.secondary)
        }
    }

    private func status(_ title: String, ok: Bool, warning: Color) -> some View {
        Label(title, systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(ok ? Color.green : warning)
    }
}

struct MicGainControls: View {
    @ObservedObject var pretest: MicPretest
    @State private var requestedGain = 0.0

    var body: some View {
        if let resetGain = pretest.resetGain, pretest.gainSettable {
            LabeledContent("Active gain", value: percent(pretest.currentGain))
            LabeledContent(pretest.tableGain == nil ? "Starting gain" : "Study gain", value: percent(resetGain))
            VStack(alignment: .leading, spacing: 8) {
                Slider(value: $requestedGain, in: 0...1, step: 0.01) {
                    Text("Trial input gain")
                }
                LabeledContent("Trial gain", value: percent(requestedGain))
                ViewThatFits(in: .horizontal) {
                    HStack { actions(resetGain) }
                    VStack(alignment: .leading) { actions(resetGain) }
                }
                .buttonStyle(.bordered)
            }
            .disabled(!pretest.canAdjustGain)
            .onAppear { requestedGain = pretest.currentGain }
            .onChange(of: pretest.currentGain) { _, gain in requestedGain = gain }
            if let error = pretest.gainError {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            Text("Trial gain applies only during this check.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("iOS reports fixed input gain for this microphone.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actions(_ resetGain: Double) -> some View {
        Button("Apply gain") { apply(requestedGain) }
        Button(pretest.tableGain == nil ? "Reset to starting gain" : "Reset to study gain") {
            apply(resetGain)
        }
    }

    private func apply(_ gain: Double) {
        pretest.applyTrialGain(gain)
        requestedGain = pretest.currentGain
    }

    private func percent(_ gain: Double) -> String {
        gain.formatted(.percent.precision(.fractionLength(0)))
    }
}
