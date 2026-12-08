import XCTest
@testable import AudioRateCore

final class ImuSummaryTests: XCTestCase {
    func testAccumulatorCountsRateAndDropouts() {
        var a = ImuStatsAccumulator()
        let interval: UInt64 = 10_000_000
        for t in [0, 10, 20, 60, 70].map({ UInt64($0) * 1_000_000 }) { a.add(tNs: t, expectedIntervalNs: interval) }
        let s = a.stats()
        XCTAssertEqual(s.count, 5)
        XCTAssertEqual(s.dropouts, 1)
        XCTAssertEqual(s.maxGapMs, 40, accuracy: 1e-9)
        XCTAssertEqual(s.firstTNs, 0)
        XCTAssertEqual(s.lastTNs, 70_000_000)
        XCTAssertEqual(s.achievedHz, 4.0 / 0.070, accuracy: 1e-9)
    }

    func testAccumulatorEmptyAndSingle() {
        var a = ImuStatsAccumulator()
        XCTAssertEqual(a.stats().achievedHz, 0)
        a.add(tNs: 5, expectedIntervalNs: 10_000_000)
        XCTAssertEqual(a.stats().count, 1)
        XCTAssertEqual(a.stats().achievedHz, 0)
        XCTAssertEqual(a.stats().dropouts, 0)
    }

    func testGapJustUnderThresholdIsNotADropout() {
        var a = ImuStatsAccumulator()
        a.add(tNs: 0, expectedIntervalNs: 10_000_000)
        a.add(tNs: 14_000_000, expectedIntervalNs: 10_000_000)
        a.add(tNs: 30_000_000, expectedIntervalNs: 10_000_000)
        XCTAssertEqual(a.stats().dropouts, 1)
    }

    func testSummaryRoundTripsWithSnakeCase() throws {
        let s = ImuSensorStats(count: 6000, achievedHz: 99.9, dropouts: 0, maxGapMs: 10.4, firstTNs: 1, lastTNs: 2)
        let sum = ImuSummary(file: "imu_A.csv", requestedHz: 100, acc: s, gyr: s, startHostNs: 0, clockDeltaMs: 12.5, errors: 0)
        let enc = SessionMetadata.encoder()
        let json = String(decoding: try enc.encode(sum), as: UTF8.self)
        XCTAssertTrue(json.contains("\"requested_hz\""))
        XCTAssertTrue(json.contains("\"clock_delta_ms\""))
        XCTAssertTrue(json.contains("\"first_t_ns\""))
        XCTAssertEqual(try SessionMetadata.decoder().decode(ImuSummary.self, from: Data(json.utf8)), sum)
    }

    func testMotionReadbacksRule() {
        var r = CaptureReadbacksTests.allGood
        XCTAssertEqual(r.validate(), [])
        r.motion = MotionReadbacks(accelerometerAvailable: true, gyroAvailable: true, requestedHz: 100)
        XCTAssertEqual(r.validate(), [])
        r.motion = MotionReadbacks(accelerometerAvailable: false, gyroAvailable: true, requestedHz: 100)
        XCTAssertEqual(r.validate().map(\.code), ["motion_unavailable"])
        r.motion = MotionReadbacks(accelerometerAvailable: true, gyroAvailable: false, requestedHz: 100)
        XCTAssertEqual(r.validate().map(\.code), ["motion_unavailable"])
    }

    func testMetadataSchemaOneWithImuNullAndValue() throws {
        var m = SessionMetadata(appVersion: "0.1", createdAt: Date(timeIntervalSince1970: 0),
                                bundleIdLocal: "TEST_2026-09-23_141502",
                                readbacks: CaptureReadbacksTests.allGood, faults: [])
        var json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertTrue(json.contains("\"schema_version\" : 3"))
        XCTAssertTrue(json.contains("\"imu\" : null"))
        let s = ImuSensorStats(count: 1, achievedHz: 0, dropouts: 0, maxGapMs: 0, firstTNs: nil, lastTNs: nil)
        m.imu = ImuSummary(file: "imu_A.csv", requestedHz: 100, acc: s, gyr: s, startHostNs: 7, clockDeltaMs: nil, errors: 0)
        json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        let back = try SessionMetadata.decoder().decode(SessionMetadata.self, from: Data(json.utf8))
        XCTAssertEqual(back, m)
        XCTAssertEqual(BundlePaths.imuFileName, "imu_A.csv")
    }
}
