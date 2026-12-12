import XCTest
@testable import AudioRateCore

final class TapTallyTests: XCTestCase {
    func testCountsTaps() {
        var t = TapTally()
        XCTAssertEqual(t.count, 0)
        XCTAssertTrue(t.tap(atS: 0))
        XCTAssertTrue(t.tap(atS: 0.8))
        XCTAssertTrue(t.tap(atS: 1.6))
        XCTAssertTrue(t.tap(atS: 14.9))
        XCTAssertEqual(t.count, 4)
    }

    func testIgnoresDoubleTouchWithin200ms() {
        var t = TapTally()
        XCTAssertTrue(t.tap(atS: 1.0))
        XCTAssertFalse(t.tap(atS: 1.1))          // a double touch
        XCTAssertFalse(t.tap(atS: 1.199))
        XCTAssertTrue(t.tap(atS: 1.2))           // 0.2 s after the last accepted tap counts (300 a minute)
        XCTAssertFalse(t.tap(atS: 1.3))          // measured from the last ACCEPTED tap, 1.2
        XCTAssertTrue(t.tap(atS: 1.45))
        XCTAssertEqual(t.count, 3)
    }

    func testIgnoresTapsOutsideTheRound() {
        var t = TapTally()
        XCTAssertFalse(t.tap(atS: -0.01))
        XCTAssertFalse(t.tap(atS: 15))
        XCTAssertFalse(t.tap(atS: 20))
        XCTAssertFalse(t.tap(atS: .nan))
        XCTAssertEqual(t.count, 0)
        XCTAssertTrue(t.tap(atS: 14.99))
        XCTAssertEqual(t.count, 1)
    }

    func testPresetUsesTallyInRangeElseFallback() {
        var t = TapTally()
        XCTAssertEqual(t.preset(in: 8...35, fallback: 17), 17)            // no taps
        for i in 0..<17 { XCTAssertTrue(t.tap(atS: Double(i) * 0.8)) }
        XCTAssertEqual(t.preset(in: 8...35, fallback: 25), 17)
        var many = TapTally()
        for i in 0..<60 { XCTAssertTrue(many.tap(atS: Double(i) * 0.24)) }
        XCTAssertEqual(many.count, 60)
        XCTAssertEqual(many.preset(in: 8...35, fallback: 17), 17)          // 60 lies outside 8...35
        XCTAssertEqual(many.preset(in: 8...60, fallback: 25), 60)
    }

    // The counts screen's wording around a round.

    func testCountRoundTitles() {
        XCTAssertEqual(DemoFlow.countRoundTitle(index: 0, setup: .quick), "Your count")
        XCTAssertEqual(DemoFlow.countRoundTitle(index: 0, setup: .full), "First count")
        XCTAssertEqual(DemoFlow.countRoundTitle(index: 1, setup: .full), "Second count")
        XCTAssertEqual(DemoFlow.countRoundTitle(index: 2, setup: .full), "Third count")
    }

    func testTappedNote() {
        XCTAssertEqual(DemoFlow.tappedNote(0), "No taps. Set the number you counted.")
        XCTAssertEqual(DemoFlow.tappedNote(17), "Tapped 17. Adjust if you miscounted.")
    }
}
