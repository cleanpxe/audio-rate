import XCTest
@testable import AudioRateCore

final class TakeawayTests: XCTestCase {
    func testNamesTheZoneWithTheMostTime() {
        let z: [Zone: Double] = [.veryLight: 260, .light: 450, .moderate: 1395, .vigorous: 405, .nearMaximal: 0]
        XCTAssertEqual(DemoFlow.takeaway(secondsInZone: z, durationS: 2510), "Most time in moderate: 23:15 of 41:50")
    }

    func testTieGoesToTheHarderZone() {
        XCTAssertEqual(DemoFlow.takeaway(secondsInZone: [.light: 60, .vigorous: 60], durationS: 120),
                       "Most time in vigorous: 1:00 of 2:00")
    }

    func testNilWithoutAReading() {
        XCTAssertNil(DemoFlow.takeaway(secondsInZone: [:], durationS: 300))
        XCTAssertNil(DemoFlow.takeaway(secondsInZone: [.moderate: 0], durationS: 300))
    }
}
