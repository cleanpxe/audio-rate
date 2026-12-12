import Foundation

/// Intensity zones on the %HRR scale. Cuts at 30, 40, 60 and 90.
public enum Zone: Int, CaseIterable {
    case veryLight, light, moderate, vigorous, nearMaximal

    /// Values below 0 land in `veryLight`, above 100 in `nearMaximal`. NaN is a caller bug: callers pass only values
    /// from `DemoDisplay.current`, which is never NaN.
    public init(hrr: Double) {
        precondition(!hrr.isNaN, "Zone(hrr:) needs a number; pass only values from DemoDisplay.current")
        switch hrr {
        case ..<30: self = .veryLight
        case ..<40: self = .light
        case ..<60: self = .moderate
        case ..<90: self = .vigorous
        default: self = .nearMaximal
        }
    }

    public var name: String {
        switch self {
        case .veryLight: return "Very light"
        case .light: return "Light"
        case .moderate: return "Moderate"
        case .vigorous: return "Vigorous"
        case .nearMaximal: return "Near maximal"
        }
    }
}

/// The screens of the demo, in full-setup order.
public enum DemoStep: String, CaseIterable {
    case welcome, consent, microphone, age, findPulse, rest, counts, ready, workout, pulseCheck, summary
}

public enum DemoDisplay {
    /// The %HRR to show: only in the workout, not masked, with a finite shown value and a finite breathing rate.
    /// nil means "no reading".
    public static func current(_ r: DemoReading) -> Double? {
        guard r.phase == .workout, !r.masked, let v = r.shownHRR, v.isFinite, r.hand.breathsPerMin.isFinite else { return nil }
        return v
    }

    /// The ceiling flag: the estimate is at or above 55 %HRR.
    public static func likelyHarder(_ hrr: Double) -> Bool { hrr >= 55 }

    /// The whole number the screen shows: rounded to nearest (halves away from zero), clamped to 0...100. The zone,
    /// the ceiling flag, time in zone, the trace and the summary all derive from it, so they never disagree with it.
    /// NaN is a caller bug (asserts in debug) and shows 0, never 100.
    public static func percent(_ hrr: Double) -> Int {
        assert(!hrr.isNaN, "DemoDisplay.percent needs a number")
        return clampedPercent(hrr)
    }

    static func clampedPercent(_ hrr: Double) -> Int {
        guard !hrr.isNaN else { return 0 }
        return Int(max(0, min(100, hrr.rounded(.toNearestOrAwayFromZero))))
    }

    /// The zone of the shown number.
    public static func zone(_ hrr: Double) -> Zone { Zone(hrr: Double(percent(hrr))) }

    /// The ceiling flag for the shown number.
    public static func likelyHarderShown(_ hrr: Double) -> Bool { likelyHarder(Double(percent(hrr))) }
}

public enum PulseCount {
    /// Beats in 15 s (32-140 bpm).
    public static let countRange = 8...35
    public static let ageRange = 10...100

    public enum Outcome: Equatable { case restingHR(Double), needThird, invalid(String) }

    /// 1 count -> x4; 2 counts within 1 beat -> mean x4; further apart -> `.needThird`; 3 counts -> median x4.
    public static func resolve(_ counts: [Int]) -> Outcome {
        guard !counts.isEmpty else { return .invalid("Enter the number of beats you counted in 15 seconds.") }
        guard counts.count <= 3 else { return .invalid("At most three counts are accepted.") }
        guard counts.allSatisfy({ countRange.contains($0) }) else {
            return .invalid("A 15-second count should be between \(countRange.lowerBound)–\(countRange.upperBound) beats.")
        }
        switch counts.count {
        case 1: return .restingHR(Double(counts[0]) * 4)
        case 2:
            guard abs(counts[0] - counts[1]) <= 1 else { return .needThird }
            return .restingHR(Double(counts[0] + counts[1]) / 2 * 4)
        default: return .restingHR(Double(counts.sorted()[1]) * 4)
        }
    }

    /// nil when the age is valid, else a message naming the range.
    public static func validateAge(_ age: Int) -> String? {
        ageRange.contains(age) ? nil : "Age should be between \(ageRange.lowerBound)–\(ageRange.upperBound)."
    }

    /// 208 - 0.7 x age.
    public static func hrMax(age: Int) -> Double { 208 - 0.7 * Double(age) }

    /// Heart rate at a given %HRR: rest + hrr/100 x (max - rest). Propagates NaN; not clamped.
    public static func bpm(hrr: Double, restingHR: Double, hrMax: Double) -> Double {
        restingHR + hrr / 100 * (hrMax - restingHR)
    }
}

public enum SetupMode: String, CaseIterable {
    case quick, full

    public var restSeconds: Int { self == .quick ? 60 : 180 }
    public var steps: [DemoStep] {
        switch self {
        case .full: return DemoStep.allCases
        case .quick: return [.consent, .microphone, .age, .rest, .counts, .ready, .workout, .summary]
        }
    }
}

public struct DemoSummary: Equatable {
    static let hopS = 5.0, capS = 3600.0
    public let durationS: Double
    /// Workout windows with a reading / all workout windows (0 when none).
    public let readingShare: Double
    public let secondsInZone: [Zone: Double]
    public let breathingRest, breathingMean, breathingPeak: Double
    /// Workout longer than 3600 s.
    public let ranPastCap: Bool

    public init(readings: [DemoReading]) {
        let workout = readings.filter { $0.phase == .workout }
        durationS = Self.hopS * Double(workout.count)
        let shown = workout.compactMap(DemoDisplay.current)
        readingShare = workout.isEmpty ? 0 : Double(shown.count) / Double(workout.count)
        var zones = Dictionary(uniqueKeysWithValues: Zone.allCases.map { ($0, 0.0) })
        for v in shown { zones[DemoDisplay.zone(v), default: 0] += Self.hopS }
        secondsInZone = zones
        let rest = readings.filter { $0.phase == .rest }.map(\.hand.breathsPerMin).filter(\.isFinite).sorted()
        if rest.isEmpty { breathingRest = .nan }
        else if rest.count % 2 == 1 { breathingRest = rest[rest.count / 2] }
        else { breathingRest = (rest[rest.count / 2 - 1] + rest[rest.count / 2]) / 2 }
        let br = workout.map(\.hand.breathsPerMin).filter(\.isFinite)
        breathingMean = br.isEmpty ? .nan : br.reduce(0, +) / Double(br.count)
        breathingPeak = br.max() ?? .nan
        ranPastCap = durationS > Self.capS
    }

    /// NaN-aware equality (the breathing fields are NaN when nothing was found).
    public static func == (a: DemoSummary, b: DemoSummary) -> Bool {
        func same(_ x: Double, _ y: Double) -> Bool { x == y || (x.isNaN && y.isNaN) }
        return a.durationS == b.durationS && a.readingShare == b.readingShare && a.secondsInZone == b.secondsInZone
            && same(a.breathingRest, b.breathingRest) && same(a.breathingMean, b.breathingMean)
            && same(a.breathingPeak, b.breathingPeak) && a.ranPastCap == b.ranPastCap
    }
}
