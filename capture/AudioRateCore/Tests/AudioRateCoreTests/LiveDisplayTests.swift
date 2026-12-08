import XCTest
@testable import AudioRateCore

final class LiveDisplayTests: XCTestCase {
    private func sine(hz: Double, rmsDbfs: Double, rate: Double, seconds: Double) -> [Float] {
        let peak = pow(10, rmsDbfs / 20) * sqrt(2)
        return (0..<Int(rate * seconds)).map { Float(peak * sin(2 * .pi * hz * Double($0) / rate)) }
    }

    func testBinCentredToneLightsTheRightRowAtTheRightLevel() {
        let s = SpectrogramBuilder(sampleRate: 48000)
        XCTAssertEqual(s.rows, 171)                                     // 0…4 kHz at 23.4375 Hz per bin
        let hz = 43 * 48000.0 / 2048                                     // 1007.8 Hz, exactly bin 43
        s.append(sine(hz: hz, rmsDbfs: -20, rate: 48000, seconds: 1.0))
        let cols = s.snapshot()
        XCTAssertEqual(cols.count, 10)                                   // 10 columns per second
        let last = cols.last!
        XCTAssertEqual(last.firstIndex(of: last.max()!), 43)
        XCTAssertEqual(last[43], -20, accuracy: 0.3)
        XCTAssertEqual(s.rowFrequency(43), hz, accuracy: 1e-9)
    }

    func testSilenceStaysAtTheFloor() {
        let s = SpectrogramBuilder(sampleRate: 16000, floorDb: -100, ceilDb: -20)
        s.append([Float](repeating: 0, count: 16000))
        for col in s.snapshot() { XCTAssertTrue(col.allSatisfy { $0 == -100 }) }
    }

    func testLoudInputIsClampedAtTheCeiling() {
        let s = SpectrogramBuilder(sampleRate: 48000, floorDb: -100, ceilDb: -20)
        s.append(sine(hz: 43 * 48000.0 / 2048, rmsDbfs: -3, rate: 48000, seconds: 0.5))
        XCTAssertEqual(s.snapshot().last!.max()!, -20)
    }

    func testNarrowbandBluetoothShowsNyquistAtFourKilohertz() {
        let s = SpectrogramBuilder(sampleRate: 8000)
        let amplitude = Float(0.01)
        s.append((0..<8000).map { $0.isMultiple(of: 2) ? amplitude : -amplitude })
        let last = s.snapshot().last!
        let nyquist = s.fftSize / 2
        XCTAssertEqual(s.rowFrequency(nyquist), 4000)
        XCTAssertEqual(last.firstIndex(of: last.max()!), nyquist)
        XCTAssertEqual(last[nyquist], -40, accuracy: 0.3)
    }

    func testHistoryRollsAfterTwentySeconds() {
        let s = SpectrogramBuilder(sampleRate: 8000)
        s.append([Float](repeating: 0, count: 8000 * 25))
        XCTAssertEqual(s.columnsCapacity, 200)
        XCTAssertEqual(s.snapshot().count, 200)
        s.reset()
        XCTAssertEqual(s.snapshot().count, 0)
    }

    func testChunkedInputEqualsOneShot() {
        let a = SpectrogramBuilder(sampleRate: 16000), b = SpectrogramBuilder(sampleRate: 16000)
        let x = sine(hz: 700, rmsDbfs: -30, rate: 16000, seconds: 2)
        a.append(x)
        stride(from: 0, to: x.count, by: 1234).forEach { b.append(Array(x[$0..<min(x.count, $0 + 1234)])) }
        XCTAssertEqual(a.snapshot(), b.snapshot())
    }

    func testTimedSeriesKeepsOnlyTheWindow() {
        var t = TimedSeries(windowSeconds: 20)
        for i in 0..<(130 * 30) { t.append(timeNs: UInt64(i) * 1_000_000_000 / 130, value: Float(i)) }
        let snap = t.snapshot()
        XCTAssertEqual(snap.times.last!, UInt64(130 * 30 - 1) * 1_000_000_000 / 130)
        XCTAssertGreaterThanOrEqual(snap.times.first!, snap.times.last! - 20_000_000_000)
        XCTAssertEqual(snap.times.count, snap.values.count)
        XCTAssertEqual(Double(snap.times.count), 20 * 130, accuracy: 2)
        t.reset()
        XCTAssertTrue(t.snapshot().times.isEmpty)
    }

    func testTimedSeriesIgnoresOutOfOrderSamples() {
        var t = TimedSeries(windowSeconds: 20)
        t.append(timeNs: 100, value: 1); t.append(timeNs: 50, value: 2); t.append(timeNs: 200, value: 3)
        XCTAssertEqual(t.snapshot().values, [1, 3])
    }
}
