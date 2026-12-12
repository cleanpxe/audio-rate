import XCTest
@testable import AudioRateCore

final class FunEstimatesTests: XCTestCase {
    private func reading(_ w: Int, phase: Phase = .workout, br: Double = 24, shown: Double? = 50) -> DemoReading {
        DemoReading(window: w, startS: Double(w) * 5, endS: Double(w) * 5 + 10, phase: phase, masked: false,
                    hand: HandMeasurements(breathsPerMin: br, modulationDb: 1, centroidHz: 1000, highBandDbfs: -60),
                    inputs: nil, rawHRR: nil, shownHRR: shown)
    }

    /// 12 windows are one minute.
    func testBreathsSumTheWorkoutRate() {
        let minute = (0..<12).map { reading($0) }
        XCTAssertEqual(FunEstimates.breaths(minute), 24)
        XCTAssertEqual(FunEstimates.breaths(minute + [reading(12, phase: .rest, br: 600)]), 24)   // rest is not counted
        XCTAssertEqual(FunEstimates.breaths(minute + [reading(12, br: .nan)]), 24)                // no rate: skipped
        XCTAssertNil(FunEstimates.breaths([reading(0, br: .nan)]))
        XCTAssertNil(FunEstimates.breaths([]))
    }

    /// Rest 60, age 20: HRmax 194, so 50 %HRR is 127 bpm.
    func testHeartbeatsSumTheEstimatedBpm() {
        let shown = [Double?](repeating: 50, count: 12)
        XCTAssertEqual(FunEstimates.heartbeats(shown: shown, restingHR: 60, age: 20), 127)
        XCTAssertEqual(FunEstimates.heartbeats(shown: shown + [nil], restingHR: 60, age: 20), 127)
        XCTAssertNil(FunEstimates.heartbeats(shown: shown, restingHR: nil, age: 20))
        XCTAssertNil(FunEstimates.heartbeats(shown: [nil], restingHR: 60, age: 20))
    }

    /// Rest 60, age 20: VO2max 15.3 × 194 / 60 = 49.47. At 50 %HRR: 3.5 + 0.5 × 45.97 = 26.485 ml/kg/min.
    /// 70 kg: 1.854 l/min, 9.27 kcal in one minute.
    func testKcalWorkedExample() throws {
        let shown = [Double?](repeating: 50, count: 12)
        let k = try XCTUnwrap(FunEstimates.kcal(shown: shown, restingHR: 60, age: 20, weightKg: 70))
        XCTAssertEqual(k, 9.27, accuracy: 0.01)
        // At 0 %HRR only the resting rate is left: 3.5 × 70 / 1000 × 5 = 1.225 kcal a minute.
        let zero = try XCTUnwrap(FunEstimates.kcal(shown: [Double?](repeating: 0, count: 12), restingHR: 60, age: 20, weightKg: 70))
        XCTAssertEqual(zero, 1.225, accuracy: 0.001)
    }

    func testKcalNeedsEveryInput() {
        let shown: [Double?] = [50]
        XCTAssertNil(FunEstimates.kcal(shown: shown, restingHR: nil, age: 20, weightKg: 70))
        XCTAssertNil(FunEstimates.kcal(shown: shown, restingHR: 60, age: nil, weightKg: 70))
        XCTAssertNil(FunEstimates.kcal(shown: shown, restingHR: 60, age: 20, weightKg: nil))
        XCTAssertNil(FunEstimates.kcal(shown: shown, restingHR: 60, age: 20, weightKg: 5))
        XCTAssertNil(FunEstimates.kcal(shown: [nil], restingHR: 60, age: 20, weightKg: 70))
        XCTAssertNil(FunEstimates.kcal(shown: shown, restingHR: 0, age: 20, weightKg: 70))
    }

    func testRoundingAndEquivalents() {
        XCTAssertEqual(FunEstimates.roundedKcal(314), 310)
        XCTAssertEqual(FunEstimates.roundedKcal(315), 320)
        XCTAssertEqual(FunEstimates.roundedKcal(4), 0)
        XCTAssertEqual(FunEstimates.bananas(kcal: 310), 3)
        XCTAssertEqual(FunEstimates.kg(fromLb: 150), 68.04, accuracy: 0.01)
    }
}
