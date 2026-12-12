import Foundation

/// Where a window lies in the demo: before the seated rest was marked, from the rest mark until the workout, or in
/// the workout (window start at or after the exercise start).
public enum Phase: String { case beforeRest, rest, workout }

/// One 10 s window of the streaming chain, emitted every 5 s.
public struct DemoReading: Equatable {
    public let window: Int
    public let startS, endS: Double
    public let phase: Phase
    /// Masked by the marks known when the window was emitted.
    public let masked: Bool
    public let hand: HandMeasurements
    /// The 14 model inputs; nil until the rest reference is fixed (`startWorkout`). Earlier readings in `readings`
    /// gain their inputs at that moment; the value returned by `append` is not changed.
    public let inputs: [Double]?
    /// The tree's estimate; present whenever `inputs` is.
    public let rawHRR: Double?
    /// The shown %HRR: 0 inside the seated rest, the filtered estimate in the workout, nil when masked, before the rest,
    /// or in a window that straddles a phase boundary.
    public let shownHRR: Double?

    public init(window: Int, startS: Double, endS: Double, phase: Phase, masked: Bool, hand: HandMeasurements,
                inputs: [Double]?, rawHRR: Double?, shownHRR: Double?) {
        self.window = window; self.startS = startS; self.endS = endS; self.phase = phase; self.masked = masked
        self.hand = hand; self.inputs = inputs; self.rawHRR = rawHRR; self.shownHRR = shownHRR
    }

    func with(inputs: [Double], rawHRR: Double) -> DemoReading {
        DemoReading(window: window, startS: startS, endS: endS, phase: phase, masked: masked, hand: hand,
                    inputs: inputs, rawHRR: rawHRR, shownHRR: shownHRR)
    }
}

public enum DemoChainError: Error, Equatable {
    /// Fewer than 5 unmasked windows in the rest reference interval (the count found).
    case tooFewRestWindows(Int)
    /// Fewer than 5 of those windows have a breathing rate (the count found).
    case tooFewBreathingRates(Int)
    /// No seated rest phase among the marks.
    case noRestMark
}

/// The live FR1201R chain: audio in, one `DemoReading` per 5 s hop out. Port of `demo/score_bundle.py` with the study
/// functions it calls (`features.windows`, `model.fr1201r.inputs`, `model.fr1201r.filter`) for one recorded segment.
///
/// Every window since the start feeds the running averages, peaks and ranks. The rest reference is only known at the
/// exercise start, so the chain keeps each window's raw measurements and, when the reference is fixed, replays them
/// once to build the input state; later windows update it incrementally.
///
/// Threading: not thread-safe. Call every method (`append`, `mark`, `startWorkout`) and every read (`readings`,
/// `elapsedS`, `usableRestReadings`) on one serial queue. `append` runs the audio measurements inline (tens of ms per
/// window), so it must not be called on the audio tap's real-time thread: hand the tap's buffers to that queue.
public final class DemoChain {
    static let windowS = 10, hopS = 5
    static let maskBeforeS = 5.0, maskAfterS = 15.0
    static let maskLabels: Set<String> = ["speech", "note", "clap", "knock"]
    static let tapThroughS = 10.0
    /// A count round: the 15 s after a pulse_count mark, kept out of the rest reference. Session seconds, so DEBUG
    /// `-demoSpeed` does not scale it. `demo/score_bundle.py` COUNT_ROUND_S is the same number.
    static let countRoundS = DemoFlow.countIntervalS
    static let minRestWindows = 5
    static let tauUp = 20.0, tauDown = 20.0
    /// The labels the public `mark(_:)` accepts; the workout start goes through `startWorkout`.
    static let markLabels: Set<String> = ["rest_start", "speech", "note", "pulse_count", "rest_end"]

    public let sampleRate: Int
    public let restReferenceS: Double
    private let model: TreeModel

    public private(set) var readings: [DemoReading] = []
    /// Effective marks so far, in arrival order: (elapsed s, label).
    private(set) var marks: [(t: Double, label: String)] = []
    /// Breathing rate, modulation, centroid and 4-8 kHz reference (seated-rest medians), once fixed.
    private(set) var restReference: [Double]?
    /// The window indices that formed the rest reference.
    private(set) var restWindowIndices: [Int] = []
    /// The last `warmup_start`, once the workout has started.
    private(set) var exerciseStartS: Double?

    private var sampleCount = 0
    private var pending: [Int16] = []
    private var hand: [HandMeasurements] = []
    private var state = InputState()
    private var filterY: Double?
    private var filterPrevEnd = 0.0
    /// Set by `restExtended()`, cleared by the next `rest_end`.
    private var restRunningAgain = false
    /// The per-window measurement; replaceable by tests to exercise the failure path.
    var measure: ([Int16], Int) throws -> HandMeasurements = { try HandFeatures.extract(pcm: $0, sampleRate: $1) }
    static let noMeasurement = HandMeasurements(breathsPerMin: .nan, modulationDb: .nan, centroidHz: .nan, highBandDbfs: .nan)

    public init(sampleRate: Int, model: TreeModel, restReferenceS: Double = 180) throws {
        guard sampleRate == 16000 || sampleRate == 48000 else { throw HandFeaturesError.unsupportedRate(sampleRate) }
        precondition(restReferenceS > 0, "restReferenceS must be positive")
        self.sampleRate = sampleRate
        self.model = model
        self.restReferenceS = restReferenceS
    }

    /// Samples appended so far, in seconds.
    public var elapsedS: Double { Double(sampleCount) / Double(sampleRate) }

    /// Unmasked windows in the rest reference interval that have a breathing rate. While a timed rest runs (before the
    /// first `rest_end`, or after `restExtended()`): the trailing interval up to now. Once `rest_end` is marked: the
    /// fixed set ending at it, which does not grow on the counts and Ready screens. After `startWorkout`: the
    /// reference's own count.
    public var usableRestReadings: Int {
        let idx = exerciseStartS == nil
            ? (try? restSelection(marks: marks + [(elapsedS, "warmup_start")], useRestEnd: !restRunningAgain)) ?? []
            : restWindowIndices
        return idx.filter { hand[$0].breathsPerMin.isFinite }.count
    }

    /// Appends microphone samples; returns the readings of every window completed by them. A window whose measurement
    /// fails is emitted with all measurements NaN (shown as no reading) and the chain moves on. Marked `throws`, but
    /// nothing in it throws, so a caller's catch path does not run.
    public func append(_ samples: [Int16]) throws -> [DemoReading] {
        pending.append(contentsOf: samples)
        sampleCount += samples.count
        let n = Self.windowS * sampleRate, hop = Self.hopS * sampleRate
        var out: [DemoReading] = []
        while pending.count >= n {
            let m = (try? measure(Array(pending[0..<n]), sampleRate)) ?? Self.noMeasurement
            pending.removeFirst(hop)
            out.append(emit(m))
        }
        return out
    }

    /// Records a mark at `elapsedS`: "rest_start", "speech", "note", "pulse_count" or "rest_end" (speech and note mask;
    /// rest_end, marked when a timed rest countdown ends, ends the rest reference and masks nothing). Any other
    /// label, "warmup_start" included (use `startWorkout`), is a programming error: it asserts in debug builds and is
    /// ignored in release builds.
    public func mark(_ label: String) {
        if !markIfAccepted(label) { assertionFailure("DemoChain.mark: unaccepted label \(label)") }
    }

    /// Records the mark and returns true when `mark(_:)` accepts the label; otherwise changes nothing and returns false.
    func markIfAccepted(_ label: String) -> Bool {
        guard Self.markLabels.contains(label) else { return false }
        try? receive(label, at: elapsedS)   // cannot throw for any label but warmup_start
        return true
    }

    /// A timed rest runs again ("Rest one more minute"): `usableRestReadings` counts the trailing interval up to now
    /// until the next `rest_end`. Writes no mark; the reference still ends at the last `rest_end` if the workout
    /// started before the next one.
    public func restExtended() { restRunningAgain = true }

    /// Stamps `warmup_start` at `elapsedS` and fixes the rest reference. Throws, leaving the chain unchanged, when the
    /// rest is missing or too short.
    public func startWorkout() throws {
        try receive("warmup_start", at: elapsedS)
    }

    // MARK: - Internal entry points (also used by the tests)

    /// A mark with this label at elapsed time `t`. `warmup_start` (re)fixes the rest reference and the exercise start,
    /// as the offline scorer's last `warmup_start` does.
    func receive(_ label: String, at t: Double) throws {
        guard label == "warmup_start" else {
            marks.append((t, label))
            if label == "rest_end" { restRunningAgain = false }
            return
        }
        let all = marks + [(t, label)]
        let rest = try restSelection(marks: all)
        let bpm = rest.map { hand[$0].breathsPerMin }.filter(\.isFinite)
        if rest.count < Self.minRestWindows { throw DemoChainError.tooFewRestWindows(rest.count) }
        if bpm.count < Self.minRestWindows { throw DemoChainError.tooFewBreathingRates(bpm.count) }
        let ref = [Self.median(bpm)] + [\HandMeasurements.modulationDb, \.centroidHz, \.highBandDbfs].map { kp in
            Self.median(rest.map { hand[$0][keyPath: kp] }.filter { !$0.isNaN })
        }
        marks = all
        restReference = ref
        restWindowIndices = rest
        exerciseStartS = t
        // Replay the history once; no window emitted so far starts at or after t, so the filter starts afresh.
        state = InputState()
        filterY = nil
        for k in hand.indices {
            let x = state.step(core: core(hand[k]), end: readings[k].endS, exerciseStart: t)
            readings[k] = readings[k].with(inputs: x, rawHRR: model.predict(x))
        }
    }

    /// Emits the next window from precomputed measurements, advancing the clock to its end (tests and replays).
    @discardableResult
    func push(_ m: HandMeasurements) -> DemoReading {
        sampleCount = max(sampleCount, (readings.count * Self.hopS + Self.windowS) * sampleRate)
        return emit(m)
    }

    // MARK: - Window step

    private func emit(_ m: HandMeasurements) -> DemoReading {
        let k = readings.count
        let a = Double(k * Self.hopS), z = a + Double(Self.windowS)
        hand.append(m)
        let masked = Self.isMasked(a, z, marks: marks)
        let phases = Self.phases(marks)
        let restStart = phases.first { $0.name == "rest" }?.start
        let phase: Phase
        if let ex0 = exerciseStartS, a >= ex0 { phase = .workout }
        else if let rs = restStart, a >= rs { phase = .rest }
        else { phase = .beforeRest }

        var inputs: [Double]?, raw: Double?
        if let ex0 = exerciseStartS {
            let x = state.step(core: core(m), end: z, exerciseStart: ex0)
            inputs = x; raw = model.predict(x)
        }
        var shown: Double?
        if !masked {
            if phase == .workout, let u = raw {
                if let y = filterY {
                    let tau = u > y ? Self.tauUp : Self.tauDown
                    filterY = y + (1 - exp(-(z - filterPrevEnd) / tau)) * (u - y)
                } else {
                    filterY = u
                }
                filterPrevEnd = z
                shown = filterY
            } else if Self.phaseName(a, z, phases) == "rest" {
                shown = 0
            }
        }
        let r = DemoReading(window: k, startS: a, endS: z, phase: phase, masked: masked, hand: m,
                            inputs: inputs, rawHRR: raw, shownHRR: shown)
        readings.append(r)
        return r
    }

    private func core(_ m: HandMeasurements) -> [Double] {
        let ref = restReference!
        return [m.breathsPerMin - ref[0], m.modulationDb - ref[1], m.centroidHz - ref[2], m.highBandDbfs - ref[3]]
    }

    /// Indices of the rest reference windows for these marks: unmasked windows inside [lo, hi] of the first seated
    /// rest (`score_bundle._windows` with `features.windows.rest_interval` and `score_bundle.rest_end`). `hi` is the
    /// last `rest_end` with rest start <= t <= rest end and t <= the last `warmup_start`; without one (or with
    /// `useRestEnd` false) the rest's end at the next phase mark, and no later than the audio so far.
    /// `lo = max(rest start, hi - restReferenceS)`. A window that overlaps a count round, `[t, t + 15]` for a
    /// `pulse_count` at t (start < t + 15 and end > t), is never a reference window: taps stay out of the baseline even
    /// when *Rest one more minute* makes the reference reach back across the counts (R17). It is not masked for that.
    private func restSelection(marks: [(t: Double, label: String)], useRestEnd: Bool = true) throws -> [Int] {
        guard let rest = Self.phases(marks).first(where: { $0.name == "rest" }) else { throw DemoChainError.noRestMark }
        let ex0 = marks.filter { $0.label == "warmup_start" }.map(\.t).max() ?? .infinity
        let restEnd = useRestEnd
            ? marks.filter { $0.label == "rest_end" && rest.start <= $0.t && $0.t <= rest.end && $0.t <= ex0 }.map(\.t).max()
            : nil
        let hi = restEnd ?? min(rest.end, elapsedS)
        let lo = max(rest.start, hi - restReferenceS)
        return readings.indices.filter { k in
            let a = readings[k].startS, z = readings[k].endS
            return lo <= a && z <= hi && !Self.isMasked(a, z, marks: marks) && !Self.overlapsCountRound(a, z, marks: marks)
        }
    }

    // MARK: - Study rules (features.windows)

    static func isMasking(_ label: String) -> Bool { label.hasPrefix("rpe") || maskLabels.contains(label) }

    /// `a < t + 15 and z > t - 5` for any masking mark.
    static func isMasked(_ a: Double, _ z: Double, marks: [(t: Double, label: String)]) -> Bool {
        marks.contains { isMasking($0.label) && a < $0.t + maskAfterS && z > $0.t - maskBeforeS }
    }

    /// `a < t + 15 and z > t` for any pulse_count: the window overlaps that count round (`score_bundle`'s same test).
    static func overlapsCountRound(_ a: Double, _ z: Double, marks: [(t: Double, label: String)]) -> Bool {
        marks.contains { $0.label == "pulse_count" && a < $0.t + countRoundS && z > $0.t }
    }

    /// `features.windows.phases_for`: phase intervals from the `*_start` marks (a start followed within 10 s by
    /// another is a tap-through and dropped; a repeat of the active phase is ignored), closed by `session_end`.
    static func phases(_ marks: [(t: Double, label: String)]) -> [(start: Double, end: Double, name: String)] {
        let sorted = marks.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        let starts = sorted.filter { $0.label.hasSuffix("_start") && $0.label != "recording_start" }
            .map { (t: $0.t, phase: String($0.label.dropLast("_start".count))) }
        var kept: [(t: Double, phase: String)] = []
        var active: String?
        for (i, s) in starts.enumerated() {
            if i + 1 < starts.count, starts[i + 1].t - s.t < tapThroughS { continue }
            if s.phase == active { continue }
            kept.append(s); active = s.phase
        }
        let end = sorted.filter { $0.label == "session_end" }.map(\.t).max() ?? .infinity
        return kept.enumerated().compactMap { i, s in
            let hi = min(i + 1 < kept.count ? kept[i + 1].t : end, end)
            return s.t < hi ? (s.t, hi, s.phase) : nil
        }
    }

    /// The phase that contains the whole window, else "boundary".
    static func phaseName(_ a: Double, _ z: Double, _ phases: [(start: Double, end: Double, name: String)]) -> String {
        phases.first { $0.start <= a && z <= $0.end }?.name ?? "boundary"
    }

    /// numpy median (mean of the two middle values for an even count); NaN when empty.
    static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return .nan }
        let s = v.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }
}

/// Incremental state of `model.fr1201r.inputs.build_inputs` for one recorded segment, fed in time order.
struct InputState {
    static let capS = 3600.0, peakWindowS = 300.0, minPrior = 6

    private var e45: [Double]?
    private var e15: [Double]?
    private var prevEnd = 0.0
    private var peaks: [(end: Double, v: [Double])] = []
    private var sorted: [[Double]] = [[], []]

    /// The 14 inputs for the next window; `core` = breathing rate, modulation, centroid, 4-8 kHz minus their rest medians.
    mutating func step(core x: [Double], end: Double, exerciseStart: Double) -> [Double] {
        let x15 = [x[0], x[3]]
        if let s45 = e45, let s15 = e15 {
            let dt = end - prevEnd
            e45 = (0..<4).map { j in
                let s = s45[j], v = x[j]
                guard v.isFinite else { return s }
                if s.isNaN { return v }
                let a = 1 - exp(-dt / (v < s ? 45.0 / 4 : 45.0))
                return s + a * (v - s)
            }
            let a15 = 1 - exp(-dt / 15.0)
            e15 = (0..<2).map { j in
                let s = s15[j], v = x15[j]
                guard v.isFinite else { return s }
                return s.isNaN ? v : s + a15 * (v - s)
            }
        } else {
            e45 = x; e15 = x15
        }
        prevEnd = end
        let m15 = e15!

        // 15 s average minus its maximum over the last 300 s; seconds since the 4-8 kHz maximum.
        peaks.append((end, m15))
        peaks.removeAll { end - $0.end > Self.peakWindowS }
        var pk = [Double](repeating: .nan, count: 3)
        for j in 0..<2 {
            var best = -Double.infinity, at = -1
            for (i, p) in peaks.enumerated() where !p.v[j].isNaN && (at < 0 || p.v[j] > best) { best = p.v[j]; at = i }
            if at >= 0 {
                pk[j] = m15[j] - best
                if j == 1 { pk[2] = end - peaks[at].end }
            }
        }

        // Percentile among the session's earlier finite values; NaN until 6 exist.
        var rk = [Double](repeating: .nan, count: 2)
        for j in 0..<2 where x15[j].isFinite {
            let v = x15[j]
            if sorted[j].count >= Self.minPrior { rk[j] = Double(Self.bisectLeft(sorted[j], v)) / Double(sorted[j].count) }
            sorted[j].insert(v, at: Self.bisectRight(sorted[j], v))
        }

        let t = min(max(end - exerciseStart, 0), Self.capS)
        return x + e45! + pk + rk + [t]
    }

    static func bisectLeft(_ a: [Double], _ v: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let mid = (lo + hi) / 2; if a[mid] < v { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    static func bisectRight(_ a: [Double], _ v: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let mid = (lo + hi) / 2; if v < a[mid] { hi = mid } else { lo = mid + 1 } }
        return lo
    }
}
