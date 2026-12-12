import Foundation

/// The totals of the summary's "Additional info (estimates)" card. None of these is measured or checked against anything: they are sums of the
/// app's own estimates and textbook rules of thumb, shown with "about" and never with an accuracy figure.
/// Each workout window stands for one 5 s hop.
///
/// Sources to open before any of this is quoted outside the app (recalled, not checked):
/// - %HRR tracks % of oxygen-uptake reserve: Swain & Leutholtz 1997.
/// - VO2max ≈ 15.3 × HRmax / HRrest (ml/kg/min): Uth et al. 2004.
/// - About 5 kcal per litre of oxygen; rest is 3.5 ml/kg/min.
public enum FunEstimates {
    static let hopMin = 5.0 / 60
    static let restVO2 = 3.5                    // ml/kg/min
    static let kcalPerLitreO2 = 5.0
    public static let bananaKcal = 105.0        // one medium banana
    public static let weightRangeKg = 30.0...200.0

    /// Breaths over the workout: the breathing rate of each window that has one, times 5 s. nil when none has.
    public static func breaths(_ readings: [DemoReading]) -> Int? {
        let rates = readings.filter { $0.phase == .workout }.map(\.hand.breathsPerMin).filter(\.isFinite)
        guard !rates.isEmpty else { return nil }
        return Int((rates.reduce(0, +) * hopMin).rounded())
    }

    /// Heartbeats over the windows with a reading, from the estimated bpm. nil without a reading, a resting HR or an age.
    public static func heartbeats(shown: [Double?], restingHR: Double?, age: Int?) -> Int? {
        let bpms = shown.compactMap { DemoFlow.estimatedBpm(shown: $0, restingHR: restingHR, age: age) }
        guard !bpms.isEmpty else { return nil }
        return Int((Double(bpms.reduce(0, +)) * hopMin).rounded())
    }

    /// Energy over the windows with a reading, in kcal. Per window: oxygen use = rest + shown %HRR × (VO2max − rest),
    /// times body weight, times 5 kcal per litre. nil without a reading, a resting HR, an age or a weight in range.
    public static func kcal(shown: [Double?], restingHR: Double?, age: Int?, weightKg: Double?) -> Double? {
        guard let rest = restingHR, rest > 0, let age, let kg = weightKg, weightRangeKg.contains(kg) else { return nil }
        let vo2max = max(restVO2, 15.3 * PulseCount.hrMax(age: age) / rest)
        let percents = shown.compactMap { $0 }.filter(\.isFinite).map { Double(DemoDisplay.percent($0)) }
        guard !percents.isEmpty else { return nil }
        let mlPerKg = percents.reduce(0) { $0 + restVO2 + $1 / 100 * (vo2max - restVO2) } * hopMin
        return mlPerKg * kg / 1000 * kcalPerLitreO2
    }

    /// To the nearest 10, so the figure does not look more exact than it is.
    public static func roundedKcal(_ kcal: Double) -> Int { Int((kcal / 10).rounded()) * 10 }

    public static func bananas(kcal: Double) -> Int { Int((kcal / bananaKcal).rounded()) }

    public static func kg(fromLb lb: Double) -> Double { lb * 0.45359237 }
}
