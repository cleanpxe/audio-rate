import XCTest
@testable import AudioRateCore

final class MicPretestTests: XCTestCase {
    private func sine(_ amp: Float, seconds: Double, rate: Double = 48000, hz: Double = 300) -> [Float] {
        (0..<Int(seconds * rate)).map { amp * Float(sin(2 * Double.pi * hz * Double($0) / rate)) }
    }

    func testStatsOfAHalfScaleSine() {
        var s = PretestStats(sampleRate: 48000)
        s.add(sine(0.5, seconds: 2))
        XCTAssertEqual(s.peakDbfs, -6.02, accuracy: 0.05)
        XCTAssertEqual(s.breathDbfs, -9.03, accuracy: 0.1)    // RMS of a sine = peak − 3.01 dB
        XCTAssertEqual(s.railSamples, 0)
    }

    func testRailsUseTheSameThresholdAsTheWAV() {
        var s = PretestStats(sampleRate: 48000)
        s.add([1.0, -1.0, 32766.0 / 32767.0, 32765.0 / 32767.0, 0.1])
        XCTAssertEqual(s.railSamples, 3)
    }

    func testFloorAndBreathAreTheQuietAndLoudFrames() {
        var s = PretestStats(sampleRate: 1000)                       // 100-sample frames
        for i in 0..<20 { s.add([Float](repeating: i % 2 == 0 ? 0.001 : 0.5, count: 100)) }
        XCTAssertEqual(s.floorDbfs, -60.0, accuracy: 0.5)
        XCTAssertEqual(s.breathDbfs, -6.02, accuracy: 0.5)
    }

    private func step(_ gain: Double, rails: Int, peak: Double, breath: Double) -> PretestStep {
        PretestStep(gain: gain, seconds: 15, railSamples: rails, samples: 720_000, peakDbfs: peak, breathDbfs: breath, floorDbfs: breath - 30)
    }

    func testRecommendsTheHighestGainWithNoRailsAndHeadroom() {
        let steps = [step(0.75, rails: 5000, peak: 0, breath: -4), step(0.5, rails: 10, peak: -0.1, breath: -7),
                     step(0.35, rails: 0, peak: -4, breath: -10), step(0.25, rails: 0, peak: -7.5, breath: -13)]
        XCTAssertEqual(PretestAdvice.recommend(steps), .gain(0.35))
    }

    func testHeadroomRuleSkipsAPeakAboveMinusThree() {
        let steps = [step(0.75, rails: 900, peak: 0, breath: -4), step(0.5, rails: 0, peak: -2, breath: -7),
                     step(0.35, rails: 0, peak: -5, breath: -10)]
        XCTAssertEqual(PretestAdvice.recommend(steps), .gain(0.35))
    }

    func testRailsAtEveryGainWhileTheLevelDropsMeansTheGainActsAfterTheConverter() {
        let steps = [step(0.75, rails: 9000, peak: 0, breath: -4), step(0.5, rails: 8000, peak: -3.5, breath: -7.5),
                     step(0.35, rails: 8500, peak: -6.6, breath: -10.6), step(0.25, rails: 8800, peak: -9.5, breath: -13.5)]
        XCTAssertEqual(PretestAdvice.recommend(steps), .none(.gainAfterConverter))
    }

    func testALevelThatIgnoresTheGainMeansTheGainHasNoEffect() {
        let steps = [step(0.75, rails: 0, peak: -8, breath: -15), step(0.25, rails: 0, peak: -8.2, breath: -15.1)]
        XCTAssertEqual(PretestAdvice.recommend(steps), .none(.gainHasNoEffect))
    }

    func testSummaryTextIsPlainAndNamesTheMic() {
        let steps = [step(0.5, rails: 0, peak: -4, breath: -10)]
        let text = PretestAdvice.summary(mic: "EarPods Microphone", portType: "USBAudio", device: "iPhone17,3",
                                         steps: steps, recommendation: .gain(0.5), date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("EarPods Microphone")); XCTAssertTrue(text.contains("0.50"))
        XCTAssertTrue(text.contains("recommended pinned gain: 0.50"))
        XCTAssertEqual(PretestAdvice.sweepGains, [0.75, 0.5, 0.35, 0.25]); XCTAssertEqual(PretestAdvice.stepSeconds, 15)
    }
}
