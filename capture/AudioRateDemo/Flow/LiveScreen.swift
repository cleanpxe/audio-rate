// The workout: zone, %HRR, the ceiling flag, estimated bpm (only with a hand count and an age), elapsed time, time in
// zone (hidden while there is no reading), a trace over the zone bands, the signal chip, the fixed caption and the
// first-use coach marks. Talking and Note are one-tap marks (no keyboard while recording); hold to stop. Every zone and flag derives from the shown whole number (DemoDisplay.percent).
import SwiftUI
import AudioRateCore

struct LiveScreen: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession
    @Environment(\.dynamicTypeSize) private var typeSize

    private var current: Double? { session.latest.flatMap(DemoDisplay.current) }
    /// Waiting for the first workout reading, no reading (masked or missing), or a reading.
    private var status: DemoFlow.LiveStatus {
        DemoFlow.liveStatus(current: current, workoutReadings: session.shownHistory.count)
    }

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                info.frame(maxWidth: .infinity, alignment: .leading)
            }
            // First use only. Above the controls, so it never covers Talking, Note or Stop.
            .overlay(alignment: .bottom) { CoachMarkCard() }
            controls
        }
        .padding()
    }

    private var harderWarning: some View {
        Warning(text: IslandFace.harderText).accessibilityIdentifier("demo.live.harder")
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                signalChip
                Spacer()
                if flow.setup == .quick {
                    Text("Quick setup").font(.caption.bold()).padding(6)
                        .background(Capsule().fill(Color.secondary.opacity(0.2)))
                        .accessibilityIdentifier("demo.live.setup")
                }
            }
            // The zone's colour carries the screen: a bar beside the zone name and number, and the name itself.
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(zone.map(ZoneStyle.color) ?? Color.secondary.opacity(0.4))
                    .frame(width: 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) { reading }
            }
            .fixedSize(horizontal: false, vertical: true)
            .animation(.easeInOut(duration: 0.3), value: zone)
            stats
            Trace(values: Array(session.shownHistory.suffix(72)))
                .frame(height: 190)
                .accessibilityIdentifier("demo.live.trace")
            Text(session.usesSyntheticReadings ? "Generated effort readings." : "Effort is estimated from breathing sound.")
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("demo.live.caption")
        }
    }

    private var zone: Zone? { current.map(DemoDisplay.zone) }

    /// The zone's name and the number with its warning slot.
    @ViewBuilder private var reading: some View {
        Text(current.map { DemoDisplay.zone($0).name }
         ?? (status == .waiting ? "Waiting for the first reading" : "No reading"))
        .fixedSize(horizontal: false, vertical: true)
        .font(.largeTitle.bold())
        .foregroundStyle(zone.map(ZoneStyle.color) ?? Color.primary)
        .accessibilityIdentifier("demo.live.zone")
    if let v = current {
        // The ceiling warning sits to the right of the number, above the suffix. Its slot keeps its height
        // when hidden, so the number does not move when the reading crosses 55. At accessibility text sizes
        // there is no room beside a 60-point number: the warning goes back under it.
        HStack(alignment: .lastTextBaseline, spacing: 8) {
            Text(DemoFlow.hrrText(v))
                .font(.system(size: 60, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
                .animation(.default, value: DemoDisplay.percent(v))
                .accessibilityIdentifier("demo.live.hrr")
            VStack(alignment: .leading, spacing: 2) {
                if !typeSize.isAccessibilitySize {
                    harderWarning.font(.footnote.bold())
                        .opacity(DemoDisplay.likelyHarderShown(v) ? 1 : 0)
                        .accessibilityHidden(!DemoDisplay.likelyHarderShown(v))
                }
                Text("of heart-rate reserve").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.live.hrrSuffix")
            }
        }
        if typeSize.isAccessibilitySize, DemoDisplay.likelyHarderShown(v) { harderWarning }
    } else {
        // No reading: a plain dash, no suffix.
        Text("—")
            .font(.system(size: 60, weight: .bold, design: .rounded))
            .foregroundStyle(.secondary)
            .accessibilityLabel(status == .waiting ? "Waiting for the first reading" : "No reading")
            .accessibilityIdentifier("demo.live.hrr")
    }
    }

    /// Estimated heart rate (only with a count and an age), elapsed time and time in the current zone, as one row of
    /// labelled numbers; stacked at accessibility text sizes. Time in zone keeps its place while there is no reading.
    private var stats: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                                  : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        let inZone = DemoFlow.clock(DemoFlow.timeInZone(session.shownHistory))
        return layout {
            if let bpm = DemoFlow.estimatedBpm(shown: current, restingHR: session.restingHR, age: session.age) {
                Stat(label: "Est. heart rate", value: "\(bpm)", unit: "bpm", spoken: "About \(bpm) bpm (estimate)")
                    .accessibilityIdentifier("demo.live.bpm")
            }
            Stat(label: "Elapsed", value: DemoFlow.clock(session.workoutElapsedS), fixedDigits: true,
                 spoken: "Elapsed \(DemoFlow.clock(session.workoutElapsedS))")
                .accessibilityIdentifier("demo.live.elapsed")
            Stat(label: "In zone", value: inZone, fixedDigits: true, spoken: "In zone \(inZone)")
                .opacity(current != nil ? 1 : 0)
                .accessibilityHidden(current == nil)
                .accessibilityIdentifier("demo.live.timeInZone")
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button { session.markTalking() } label: {
                    Text("Talking").font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("demo.live.talking")
                Button { session.markNote() } label: {
                    Text("Note").font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("demo.live.note")
            }
            DemoHoldButton(title: "stop") { flow.stop() }
                .accessibilityIdentifier("demo.live.stop")
        }
    }

    private var signalChip: some View {
        let (text, symbol, tint): (String, String, Color) = switch status {
        case .reading: ("Signal good", "waveform", .green)
        case .waiting: ("Waiting", "hourglass", .gray)
        case .noReading: ("No reading", "waveform.slash", .orange)
        }
        return Label(text, systemImage: symbol)
            .font(.caption.bold()).padding(6)
            .background(Capsule().fill(tint.opacity(0.25)))
            .accessibilityIdentifier("demo.live.signal")
    }
}

/// %HRR over the last readings on the zone bands (0-100), with gaps where there was no reading. The band names sit in a
/// narrow gutter left of the plot, so the line never runs through them. Points are the shown whole numbers, so a point
/// sits in the band whose name the screen shows.
struct Trace: View {
    let values: [Double?]

    var body: some View {
        Canvas { ctx, size in
            let labels = Zone.allCases.map {
                ctx.resolve(Text(ZoneStyle.shortName($0)).font(.caption2).foregroundStyle(.secondary))
            }
            let gutter = (labels.map { $0.measure(in: size).width }.max() ?? 0) + 8
            let plot = CGRect(x: gutter, y: 0, width: max(1, size.width - gutter), height: size.height)
            func y(_ v: Double) -> CGFloat { plot.height * (1 - CGFloat(max(0, min(100, v)) / 100)) }
            for (i, z) in Zone.allCases.enumerated() {
                let b = ZoneStyle.bounds(z)
                let top = y(b.upperBound), bottom = y(b.lowerBound)
                ctx.fill(Path(roundedRect: CGRect(x: plot.minX, y: top, width: plot.width, height: bottom - top),
                              cornerRadius: 0),
                         with: .color(ZoneStyle.color(z).opacity(0.32)))
                ctx.draw(labels[i], at: CGPoint(x: gutter - 6, y: (top + bottom) / 2), anchor: .trailing)
            }
            guard values.count > 1 else { return }
            let dx = plot.width / CGFloat(max(values.count - 1, 1))
            var path = Path()
            var drawing = false
            for (i, v) in values.enumerated() {
                guard let v else { drawing = false; continue }
                let p = CGPoint(x: plot.minX + CGFloat(i) * dx, y: y(Double(DemoDisplay.percent(v))))
                if drawing { path.addLine(to: p) } else { path.move(to: p); drawing = true }
            }
            var clipped = ctx
            clipped.clip(to: Path(plot))
            clipped.stroke(path, with: .color(.primary), lineWidth: 2.5)
        }
        // The gutter labels must fit their bands: cap them at the largest standard size.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement()
        .accessibilityLabel("Trace of the last readings over the zone bands")
    }
}
