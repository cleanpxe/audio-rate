import XCTest
@testable import AudioRateCore

final class DemoMathTests: XCTestCase {
    private func reading(_ w: Int, phase: Phase, masked: Bool = false, br: Double = 20, shown: Double? = 50) -> DemoReading {
        DemoReading(window: w, startS: Double(w) * 5, endS: Double(w) * 5 + 10, phase: phase, masked: masked,
                    hand: HandMeasurements(breathsPerMin: br, modulationDb: 1, centroidHz: 1000, highBandDbfs: -60),
                    inputs: nil, rawHRR: nil, shownHRR: shown)
    }

    func testZoneCuts() {
        XCTAssertEqual(Zone(hrr: 29.9), .veryLight)
        XCTAssertEqual(Zone(hrr: 30), .light)
        XCTAssertEqual(Zone(hrr: 39.9), .light)
        XCTAssertEqual(Zone(hrr: 40), .moderate)
        XCTAssertEqual(Zone(hrr: 59.9), .moderate)
        XCTAssertEqual(Zone(hrr: 60), .vigorous)
        XCTAssertEqual(Zone(hrr: 89.9), .vigorous)
        XCTAssertEqual(Zone(hrr: 90), .nearMaximal)
        XCTAssertEqual(Zone(hrr: -5), .veryLight)
        XCTAssertEqual(Zone(hrr: 140), .nearMaximal)
        XCTAssertEqual(Zone(hrr: -.infinity), .veryLight)
        XCTAssertEqual(Zone(hrr: .infinity), .nearMaximal)
        XCTAssertEqual(Zone.allCases.map(\.name), ["Very light", "Light", "Moderate", "Vigorous", "Near maximal"])
    }

    func testPercentRoundsAndClamps() {
        XCTAssertEqual(DemoDisplay.percent(29.6), 30)
        XCTAssertEqual(DemoDisplay.percent(29.4), 29)
        XCTAssertEqual(DemoDisplay.percent(54.5), 55)
        XCTAssertEqual(DemoDisplay.percent(-3.2), 0)
        XCTAssertEqual(DemoDisplay.percent(123), 100)
    }

    /// NaN is a caller bug (percent asserts in debug); the clamp underneath must show 0, never 100.
    func testPercentOfNaNIsZeroNotHundred() {
        XCTAssertEqual(DemoDisplay.clampedPercent(.nan), 0)
        XCTAssertEqual(DemoDisplay.clampedPercent(.infinity), 100)
        XCTAssertEqual(DemoDisplay.clampedPercent(-.infinity), 0)
        XCTAssertEqual(DemoDisplay.clampedPercent(42.4), 42)
    }

    func testZoneAndFlagFollowTheShownInteger() {
        XCTAssertEqual(DemoDisplay.zone(29.6), .light)          // shown as 30%
        XCTAssertEqual(DemoDisplay.zone(29.4), .veryLight)      // shown as 29%
        XCTAssertEqual(DemoDisplay.zone(89.5), .nearMaximal)
        XCTAssertTrue(DemoDisplay.likelyHarderShown(54.5))      // shown as 55%
        XCTAssertFalse(DemoDisplay.likelyHarderShown(54.4))
    }

    func testSummaryZonesFollowTheShownInteger() {
        let s = DemoSummary(readings: [reading(0, phase: .workout, shown: 29.6), reading(1, phase: .workout, shown: 29.4)])
        XCTAssertEqual(s.secondsInZone[.light], 5)
        XCTAssertEqual(s.secondsInZone[.veryLight], 5)
    }

    func testLikelyHarderAt55() {
        XCTAssertFalse(DemoDisplay.likelyHarder(54.9))
        XCTAssertTrue(DemoDisplay.likelyHarder(55))
    }

    func testNoReadingWhenBreathingRateMissing() {
        XCTAssertEqual(DemoDisplay.current(reading(0, phase: .workout)), 50)
        XCTAssertNil(DemoDisplay.current(reading(0, phase: .workout, br: .nan)))
        XCTAssertNil(DemoDisplay.current(reading(0, phase: .workout, masked: true)))
        XCTAssertNil(DemoDisplay.current(reading(0, phase: .rest)))
        XCTAssertNil(DemoDisplay.current(reading(0, phase: .workout, shown: nil)))
        XCTAssertNil(DemoDisplay.current(reading(0, phase: .workout, shown: .nan)))
    }

    func testSingleCount() { XCTAssertEqual(PulseCount.resolve([18]), .restingHR(72)) }
    func testTwoCloseCountsAverage() { XCTAssertEqual(PulseCount.resolve([17, 18]), .restingHR(70)) }
    func testFarCountsNeedThird() { XCTAssertEqual(PulseCount.resolve([17, 20]), .needThird) }
    func testThreeCountsUseMedian() { XCTAssertEqual(PulseCount.resolve([17, 20, 18]), .restingHR(72)) }

    func testCountAndAgeRanges() {
        for bad in [0, 7, 36, 60] {
            guard case .invalid(let m) = PulseCount.resolve([bad]) else { return XCTFail("\(bad)") }
            XCTAssertTrue(m.contains("8–35"), m)
        }
        XCTAssertEqual(PulseCount.resolve([8]), .restingHR(32))
        XCTAssertEqual(PulseCount.resolve([35]), .restingHR(140))
        guard case .invalid = PulseCount.resolve([]) else { return XCTFail("empty") }
        guard case .invalid(let four) = PulseCount.resolve([17, 18, 18, 18]) else { return XCTFail("four") }
        XCTAssertTrue(four.contains("At most three"), four)
        guard case .invalid(let m) = PulseCount.resolve([17, 40]) else { return XCTFail("mixed") }
        XCTAssertTrue(m.contains("8–35"))
        XCTAssertNil(PulseCount.validateAge(10)); XCTAssertNil(PulseCount.validateAge(100))
        XCTAssertTrue(PulseCount.validateAge(9)?.contains("10–100") == true)
        XCTAssertTrue(PulseCount.validateAge(101)?.contains("10–100") == true)
    }

    func testBpm() {
        let hrMax = PulseCount.hrMax(age: 21)
        XCTAssertEqual(hrMax, 193.3, accuracy: 1e-9)
        XCTAssertEqual(PulseCount.bpm(hrr: 50, restingHR: 70, hrMax: hrMax), 131.65, accuracy: 1e-9)
    }

    func testSetupModes() {
        XCTAssertEqual(SetupMode.quick.restSeconds, 60)
        XCTAssertEqual(SetupMode.full.restSeconds, 180)
    }

    func testFullSetupSteps() {
        XCTAssertEqual(SetupMode.full.steps, [.welcome, .consent, .microphone, .age, .findPulse, .rest, .counts, .ready,
                                              .workout, .pulseCheck, .summary])
    }
    func testQuickSetupSteps() {
        XCTAssertEqual(SetupMode.quick.steps, [.consent, .microphone, .age, .rest, .counts, .ready, .workout, .summary])
    }

    func testSummary() {
        var rs = [reading(0, phase: .rest, br: 10), reading(1, phase: .rest, br: 14), reading(2, phase: .rest, br: .nan)]
        rs += [reading(3, phase: .workout, br: 20, shown: 10),
               reading(4, phase: .workout, br: 30, shown: 35),
               reading(5, phase: .workout, br: 40, shown: 95),
               reading(6, phase: .workout, masked: true, br: 50, shown: nil),
               reading(7, phase: .workout, br: .nan, shown: 50)]
        let s = DemoSummary(readings: rs)
        XCTAssertEqual(s.durationS, 25)
        XCTAssertEqual(s.readingShare, 3.0 / 5.0, accuracy: 1e-12)
        XCTAssertEqual(s.secondsInZone[.veryLight], 5); XCTAssertEqual(s.secondsInZone[.light], 5)
        XCTAssertEqual(s.secondsInZone[.nearMaximal], 5); XCTAssertEqual(s.secondsInZone[.moderate], 0)
        XCTAssertEqual(s.secondsInZone.count, 5)
        XCTAssertEqual(s.breathingRest, 12, accuracy: 1e-12)
        let odd = DemoSummary(readings: [reading(0, phase: .rest, br: 10), reading(1, phase: .rest, br: 14),
                                         reading(2, phase: .rest, br: 12)])
        XCTAssertEqual(odd.breathingRest, 12)
        XCTAssertEqual(s.breathingMean, 35, accuracy: 1e-12)   // 20, 30, 40, 50 (masked still has a rate)
        XCTAssertEqual(s.breathingPeak, 50)
        XCTAssertFalse(s.ranPastCap)
        let long = DemoSummary(readings: (0..<721).map { reading($0, phase: .workout) })
        XCTAssertEqual(long.durationS, 3605); XCTAssertTrue(long.ranPastCap)
        XCTAssertFalse(DemoSummary(readings: (0..<720).map { reading($0, phase: .workout) }).ranPastCap)
    }

    func testSummaryEmpty() {
        let s = DemoSummary(readings: [])
        XCTAssertEqual(s.durationS, 0); XCTAssertEqual(s.readingShare, 0)
        XCTAssertEqual(s.secondsInZone.count, 5)
        XCTAssertTrue(s.secondsInZone.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(s.breathingRest.isNaN && s.breathingMean.isNaN && s.breathingPeak.isNaN)
        XCTAssertFalse(s.ranPastCap)
    }
}
