// `-demoFake 1` (DEBUG builds only): synthetic readings drive the same screens with no microphone.
#if DEBUG
import Foundation
import AudioRateCore

/// One reading per 5 s of session time. Rest readings first, then a workout whose %HRR rises and falls through every
/// zone (10 → 98 → 10 over 3 min, repeating), with a "no reading" window every ninth and masks after Talking or Note.
/// The breathing rate wobbles around 14 /min at rest and rises with the %HRR, so the summary's chart has a shape.
final class FakeEngine: ReadingEngine, @unchecked Sendable {
    private let noBreath: Bool
    private let speed: Double
    private let restS: Double
    private var t = 0.0
    private var timer: DispatchSourceTimer?
    private var stored: [DemoReading] = []
    private var marks: [(t: Double, label: String)] = []
    private var restStart: Double?
    private var workoutStart: Double?
    /// The last rest_end, and whether a timed rest runs again after it (DemoChain's rule, Ruling of 2026-12-02).
    private var restEnd: Double?
    private var restRunningAgain = false
    private var phaseOfBreath = 0.0

    /// restS: the setup's rest length; usable readings count only the rest windows inside its last restS seconds.
    init(noBreath: Bool, speed: Double, restS: Double) {
        self.noBreath = noBreath; self.speed = speed; self.restS = restS
    }

    override var elapsedS: Double { t }
    override var readings: [DemoReading] { stored }

    override func begin() {
        let tick = 0.05
        let s = DispatchSource.makeTimerSource(queue: queue)
        s.schedule(deadline: .now() + tick, repeating: tick)
        s.setEventHandler { [weak self] in self?.advance(tick * (self?.speed ?? 1)) }
        timer = s
        s.resume()
    }

    override func end() { timer?.cancel(); timer = nil }

    override func take(_ label: String) -> UInt64 {
        marks.append((t, label))
        if label == "rest_start", restStart == nil { restStart = t }
        if label == "rest_end", workoutStart == nil, let r = restStart, t >= r { restEnd = t; restRunningAgain = false }
        return HostClock.nowNanoseconds()
    }

    override func startWorkout() throws {
        guard restStart != nil else { throw DemoChainError.noRestMark }
        let n = usable(atStart: true)
        if n < DemoFlow.minUsableRestReadings { throw DemoChainError.tooFewBreathingRates(n) }
        workoutStart = t
    }

    override func restExtended() { restRunningAgain = true }

    /// Unmasked rest windows with a breathing rate inside the last `restS` seconds ending at the last rest_end (the
    /// trailing interval up to now while a timed rest runs), as the chain counts them.
    private var usable: Int { usable(atStart: false) }

    private func usable(atStart: Bool) -> Int {
        let end = (atStart || !restRunningAgain) ? restEnd : nil
        let hi = workoutStart.map { restEnd ?? $0 } ?? end ?? t, lo = max(restStart ?? hi, hi - restS)
        return stored.filter {
            $0.phase == .rest && !$0.masked && $0.hand.breathsPerMin.isFinite && $0.startS >= lo && $0.endS <= hi
        }.count
    }

    private func advance(_ dt: Double) {
        t += dt
        var out: [DemoReading] = []
        while Double(stored.count * 5 + 10) <= t {
            let r = make(stored.count)
            stored.append(r)
            out.append(r)
        }
        if !out.isEmpty { publish(out, usable: usable, failed: false) }
        // A slow breathing swing between about -50 and -30 dBFS, so the meter moves.
        phaseOfBreath += dt * 2 * .pi / 4
        onUpdate?(EngineUpdate(readings: [], elapsedS: t, usable: nil, failed: false,
                               levelDbfs: Float(-40 + 10 * sin(phaseOfBreath))))
    }

    private func make(_ k: Int) -> DemoReading {
        let a = Double(k * 5), z = a + 10
        let masked = marks.contains { ["speech", "note"].contains($0.label) && a < $0.t + 15 && z > $0.t - 5 }
        let phase: Phase
        if let w = workoutStart, a >= w { phase = .workout }
        else if let r = restStart, a >= r { phase = .rest }
        else { phase = .beforeRest }
        var br = noBreath ? Double.nan : 14 + sin(Double(k) * 0.9)
        var shown: Double?
        switch phase {
        case .beforeRest: shown = nil
        case .rest: shown = masked ? nil : 0
        case .workout:
            let w = Double(k - Int((workoutStart! / 5).rounded(.up)))
            let tri = 1 - abs((w.truncatingRemainder(dividingBy: 36)) / 18 - 1)     // 0 → 1 → 0 over 3 min
            let hrr = 10 + 88 * tri
            if Int(w) % 9 == 4 { br = .nan }
            else { br = 16 + 0.18 * hrr + 1.5 * sin(w * 0.7) }
            shown = masked ? nil : hrr
        }
        let hand = HandMeasurements(breathsPerMin: br, modulationDb: 20, centroidHz: 700, highBandDbfs: -50)
        return DemoReading(window: k, startS: a, endS: z, phase: phase, masked: masked, hand: hand,
                           inputs: nil, rawHRR: shown, shownHRR: shown)
    }
}
#endif
