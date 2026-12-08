import XCTest
@testable import AudioRateCore

final class HostClockTests: XCTestCase {
    func testZeroTicksIsZeroNanoseconds() {
        XCTAssertEqual(HostClock.nanoseconds(fromTicks: 0), 0)
    }

    func testNowIsMonotonic() {
        let a = HostClock.nowNanoseconds()
        let b = HostClock.nowNanoseconds()
        XCTAssertLessThanOrEqual(a, b)
    }

    func testSecondsMatchesNanoseconds() {
        let ticks: UInt64 = 123_456_789
        let ns = HostClock.nanoseconds(fromTicks: ticks)
        XCTAssertEqual(HostClock.seconds(fromTicks: ticks), Double(ns) / 1e9, accuracy: 1e-12)
    }

    func testOneSecondAfterAnchorIsSixteenThousandSamples() {
        let anchor = AudioAnchor(hostTimeNs: 1_000_000_000, sampleTime: 0, sampleRate: 16000, systemUptimeS: 0)
        XCTAssertEqual(anchor.sampleIndex(forHostTimeNs: 2_000_000_000), 16000, accuracy: 1e-9)
    }

    func testBeforeAnchorIsNegative() {
        let anchor = AudioAnchor(hostTimeNs: 1_000_000_000, sampleTime: 0, sampleRate: 16000, systemUptimeS: 0)
        XCTAssertEqual(anchor.sampleIndex(forHostTimeNs: 500_000_000), -8000, accuracy: 1e-9)
    }

    func testSampleTimeOffsetIsHonoured() {
        let anchor = AudioAnchor(hostTimeNs: 1_000_000_000, sampleTime: 4096, sampleRate: 16000, systemUptimeS: 0)
        XCTAssertEqual(anchor.sampleIndex(forHostTimeNs: 1_000_000_000), 4096, accuracy: 1e-9)
    }

    func testHostTimeForSampleIndexInverse() {
        let anchor = AudioAnchor(hostTimeNs: 1_000_000_000, sampleTime: 0, sampleRate: 16000, systemUptimeS: 0)
        XCTAssertEqual(anchor.hostTimeNs(forSampleIndex: 16000), 2_000_000_000)
    }

    func testRoundTripIsExactForIntegerIndex() {
        let anchor = AudioAnchor(hostTimeNs: 987_654_321_000, sampleTime: 777, sampleRate: 16000, systemUptimeS: 12.5)
        let ns = anchor.hostTimeNs(forSampleIndex: 12345)
        XCTAssertEqual(anchor.sampleIndex(forHostTimeNs: ns), 12345, accuracy: 1e-6)
    }

    func testAnchorRoundTripsThroughJSON() throws {
        let anchor = AudioAnchor(hostTimeNs: 42, sampleTime: 7, sampleRate: 16000, systemUptimeS: 3.25)
        let data = try JSONEncoder().encode(anchor)
        XCTAssertEqual(try JSONDecoder().decode(AudioAnchor.self, from: data), anchor)
    }
}
