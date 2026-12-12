// Summary, the last screen of both setups: the items of the spec's Summary section, from DemoSummary and the
// session's readings, drawn with Swift Charts. A session stopped before the workout shows only that line and the count. The 0–10 rating is the shared − / + stepper (no keyboard). Done writes the rating and
// the pulse check into demo.json and returns to the chooser. The saved folder's name stays visible.
import Charts
import SwiftUI
import AudioRateCore

struct SummaryScreen: View {
    @ObservedObject var flow: FlowModel
    @ObservedObject var session: DemoSession
    @Environment(\.dynamicTypeSize) private var typeSize

    private var summary: DemoSummary? {
        if case .ended(let s) = session.state { return s }
        return nil
    }

    private var workout: [DemoReading] { session.readings.filter { $0.phase == .workout } }
    private var shown: [Double?] { workout.map(DemoDisplay.current) }

    var body: some View {
        StepScaffold(flow: flow, step: .summary, title: "Summary", id: "summary",
                     primary: PrimaryAction(title: "Done", id: "demo.summary.done", busy: true) { flow.done() }) {
            if flow.setup == .quick {
                Text("Quick setup: a 1-minute rest and one count or none. The model was built with a 3-minute rest, so a 1-minute rest is less tested.")
                    .font(.caption.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.2)))
                    .accessibilityIdentifier("demo.summary.setup")
            }
            if session.autoStopped {
                Text(DemoFlow.autoStopMessage)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.summary.autoStop")
            }
            if let note = session.endNote {
                Warning(text: note).accessibilityIdentifier("demo.summary.reason")
            }
            if summary != nil, DemoFlow.stoppedBeforeWorkout(session.readings) {
                Text("Stopped before the workout started.")
                    .font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("demo.summary.noWorkout")
                pulseCountLine
            } else if let s = summary {
                numbers(s)
                section("Time in each zone") { ZoneBars(summary: s) }
                    .accessibilityIdentifier("demo.summary.zones")
                section("Heart-rate reserve over the workout") { HRRTrace(shown: shown) }
                    .accessibilityIdentifier("demo.summary.trace")
                section("Breathing rate") {
                    Text(breathingLine(s)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("demo.summary.breathing")
                    BreathingChart(readings: session.readings)
                }
                FunCard(readings: session.readings, shown: shown, restingHR: session.restingHR, age: session.age)
                if s.ranPastCap {
                    Warning(text: "The workout ran past 60 minutes. After 60 minutes the model's time input stops growing.")
                        .accessibilityIdentifier("demo.summary.cap")
                }
            }
            rating
            Text(session.usesSyntheticReadings
                 ? "The workout, effort, and breathing readings in this summary are simulated."
                 : "These values estimate effort from breathing sound. Effort can be underestimated at higher intensities.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.summary.howToRead")
            if let msg = flow.finishMessage {
                Warning(text: msg).accessibilityIdentifier("demo.summary.message")
            }
            if let name = session.bundleName {
                Text("Saved as \(name)").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("demo.summary.bundle")
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder private func numbers(_ s: DemoSummary) -> some View {
        // One sentence first, then the three numbers as tiles; the charts follow.
        if let line = DemoFlow.takeaway(secondsInZone: s.secondsInZone, durationS: s.durationS) {
            Text(line).font(.title3.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.summary.takeaway")
        }
        let share = Int((s.readingShare * 100).rounded())
        let range = session.restingHR == nil ? nil
            : DemoFlow.estimatedBpmRange(shown: shown, restingHR: session.restingHR, age: session.age)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                                  : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            Stat(label: "Workout", value: DemoFlow.clock(s.durationS), fixedDigits: true, spoken: "Workout: \(DemoFlow.clock(s.durationS))")
                .accessibilityIdentifier("demo.summary.duration")
            Stat(label: "With a reading", value: "\(share)%", spoken: "With a reading: \(share)% of the workout")
                .accessibilityIdentifier("demo.summary.share")
            if let r = range {
                Stat(label: "Est. heart rate", value: "\(r.low)–\(r.high)", unit: "bpm",
                     spoken: "Estimated heart rate: about \(r.low)–\(r.high) bpm")
                    .accessibilityIdentifier("demo.summary.bpm")
            }
        }
        .card()
        if session.restingHR == nil { pulseCountLine }
        if let count = flow.pulseCheck {
            Text("Pulse check: you counted \(DemoFlow.pulseCheckBpm(count)) bpm. "
                 + (flow.estimatedBpmNow.map { "The last estimate was about \($0) bpm. " } ?? "There was no estimate. ")
                 + "A rough check only: heart rate falls quickly once you stop.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.summary.pulseCheck")
        }
    }

    /// Why there is no bpm: no count entered, or counts that did not agree. Shown only without a resting HR.
    @ViewBuilder private var pulseCountLine: some View {
        if session.restingHR == nil {
            Text(session.counts.isEmpty
                 ? "No heart-rate estimate: no pulse count was entered."
                 : "No heart-rate estimate: your counts (\(session.counts.map(String.init).joined(separator: ", "))) did not agree.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("demo.summary.noBpm")
        } else if let hr = session.restingHR {
            Text("Resting heart rate from your counts: \(Int(hr.rounded())) bpm")
                .accessibilityIdentifier("demo.summary.restingHR")
        }
    }

    private var rating: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How hard did it feel?").font(.headline)
            Text("0 is no effort at all, 10 is the hardest you can imagine. Tap + to start at 0.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            NumberStepper(value: flow.rating, range: DemoFlow.ratingRange, id: "demo.summary.rating", label: "Rating",
                          unsetText: "Not rated") { flow.stepRating(by: $0) }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .card()
        .accessibilityElement(children: .contain)
    }

    private func breathingLine(_ s: DemoSummary) -> String {
        func f(_ v: Double) -> String { v.isFinite ? "\(Int(v.rounded()))" : "—" }
        return "At rest \(f(s.breathingRest)) · workout average \(f(s.breathingMean)) · peak \(f(s.breathingPeak)) breaths per minute"
    }
}

/// "Additional info (estimates)": totals summed from the app's own estimates (FunEstimates). No accuracy figure;
/// the title says "estimates" and every line says "about". The weight is asked here, where it is first needed, with a stepper (no keyboard); it stays on this
/// phone (UserDefaults) and is not written to the session bundle.
private struct FunCard: View {
    let readings: [DemoReading]
    let shown: [Double?]
    let restingHR: Double?
    let age: Int?
    /// 0 means not entered. Held in the unit it was entered in, so stepping never drifts.
    @AppStorage("demo.fun.weight") private var weight = 0.0
    @AppStorage("demo.fun.weightInLb") private var inLb = true

    private var weightKg: Double? { weight > 0 ? (inLb ? FunEstimates.kg(fromLb: weight) : weight) : nil }
    private var range: ClosedRange<Double> { inLb ? 70...440 : 30...200 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Additional info (estimates)").font(.headline)
            if let n = FunEstimates.breaths(readings) {
                row("Breaths heard", "about \(n.formatted())").accessibilityIdentifier("demo.summary.fun.breaths")
            }
            if let n = FunEstimates.heartbeats(shown: shown, restingHR: restingHR, age: age) {
                row("Heartbeats (estimate)", "about \(n.formatted())").accessibilityIdentifier("demo.summary.fun.beats")
            }
            if restingHR != nil, age != nil {
                if let k = FunEstimates.kcal(shown: shown, restingHR: restingHR, age: age, weightKg: weightKg) {
                    row("Energy (rough)", "about \(FunEstimates.roundedKcal(k)) kcal")
                        .accessibilityIdentifier("demo.summary.fun.kcal")
                    row("That is roughly", "\(FunEstimates.bananas(kcal: k)) bananas")
                        .accessibilityIdentifier("demo.summary.fun.equivalents")
                }
                weightEntry
            }
        }
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo.summary.fun")
    }

    @ViewBuilder private var weightEntry: some View {
        if weight > 0 {
            Stepper(value: $weight, in: range, step: inLb ? 5 : 2) {
                Text("Weight \(Int(weight)) \(inLb ? "lb" : "kg")")
            }
            .accessibilityIdentifier("demo.summary.fun.weight")
        } else {
            Text("Add your weight for a rough energy figure. It stays on this phone.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Use pounds") { inLb = true; weight = 150 }.accessibilityIdentifier("demo.summary.fun.useLb")
                Button("Use kilograms") { inLb = false; weight = 70 }.accessibilityIdentifier("demo.summary.fun.useKg")
            }
            .buttonStyle(.bordered)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontDesign(.rounded).multilineTextAlignment(.trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Minutes in each zone, one vertical bar per zone.
private struct ZoneBars: View {
    let summary: DemoSummary
    /// Grows with the text size so the labels keep their room.
    @ScaledMetric(relativeTo: .body) private var chartHeight: CGFloat = 220

    var body: some View {
        // Vertical bars, one per zone, with the time above each bar and minutes on the left axis.
        Chart(Zone.allCases, id: \.self) { z in
            let s = summary.secondsInZone[z] ?? 0
            BarMark(x: .value("Zone", ZoneStyle.shortName(z)), y: .value("Minutes", s / 60))
                .foregroundStyle(ZoneStyle.color(z))
                .annotation(position: .top) {
                    Text(DemoFlow.clock(s)).font(.system(.caption, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
        }
        .chartXScale(domain: Zone.allCases.map(ZoneStyle.shortName))
        .chartYAxisLabel("Minutes")
        .frame(height: chartHeight)
        .accessibilityLabel("Time in each zone")
    }
}

/// The shown %HRR (whole numbers) across the workout, on the zone bands, with gaps where there was no reading.
private struct HRRTrace: View {
    let shown: [Double?]

    var body: some View {
        let runs = DemoFlow.runs(shown)
        Chart {
            ForEach(Zone.allCases, id: \.self) { z in
                RectangleMark(yStart: .value("From", ZoneStyle.bounds(z).lowerBound),
                              yEnd: .value("To", ZoneStyle.bounds(z).upperBound))
                    .foregroundStyle(ZoneStyle.color(z).opacity(0.2))
            }
            ForEach(runs.indices, id: \.self) { r in
                ForEach(runs[r], id: \.index) { p in
                    LineMark(x: .value("Minutes", Double(p.index) * 5 / 60),
                             y: .value("%HRR", DemoDisplay.percent(p.value)),
                             series: .value("Run", r))
                        .foregroundStyle(Color.primary)
                    if runs[r].count == 1 {
                        PointMark(x: .value("Minutes", Double(p.index) * 5 / 60),
                                  y: .value("%HRR", DemoDisplay.percent(p.value)))
                            .foregroundStyle(Color.primary)
                            .symbolSize(12)
                    }
                }
            }
        }
        .chartYScale(domain: 0...100)
        // The time axis ends at the last workout window, not at the next round number.
        .chartXScale(domain: 0...max(Double(shown.count - 1) * 5 / 60, 5.0 / 60))
        // Labels centred on their ticks with room after the last one, so a tick near the end is not cut to "…".
        .chartXScale(range: .plotDimension(endPadding: 12))
        .chartXAxis { AxisMarks { _ in AxisGridLine(); AxisTick(); AxisValueLabel(anchor: .top) } }
        .chartXAxisLabel("Minutes into the workout")
        .chartYAxisLabel("%HRR")
        .frame(height: 200)
        .accessibilityLabel("Heart-rate reserve over the workout, with gaps where there was no reading")
    }
}

/// Breathing rate over the whole recording (rest and workout), with a line where the workout started.
private struct BreathingChart: View {
    let readings: [DemoReading]

    var body: some View {
        let kept = readings.filter { $0.phase != .beforeRest }
        let runs = DemoFlow.runs(kept.map { $0.hand.breathsPerMin })
        let start = readings.first { $0.phase == .workout }?.startS
        Chart {
            ForEach(runs.indices, id: \.self) { r in
                ForEach(runs[r], id: \.index) { p in
                    LineMark(x: .value("Minutes", kept[p.index].endS / 60),
                             y: .value("Breaths per minute", p.value),
                             series: .value("Run", r))
                        .foregroundStyle(Color.teal)
                }
            }
            if let start {
                RuleMark(x: .value("Workout start", start / 60))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("Workout").font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
        // Ends at the last window of the recording.
        .chartXScale(domain: 0...max((kept.last?.endS ?? 0) / 60, 5.0 / 60))
        .chartXAxisLabel("Minutes since recording started")   // the unit is in the line above the chart
        .frame(height: 180)
        .padding(.top, 14)   // room for the "Workout" label, which is drawn above the plot
        .accessibilityLabel("Breathing rate over the recording")
        .accessibilityIdentifier("demo.summary.breathingChart")
    }
}
