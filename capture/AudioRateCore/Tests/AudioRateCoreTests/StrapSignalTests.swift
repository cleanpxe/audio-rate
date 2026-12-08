import XCTest
@testable import AudioRateCore

final class StrapSignalTests: XCTestCase {
    private let s = UInt64(1_000_000_000)

    func testRRArrivingIsGoodEvenWhenTheContactFlagIsFalse() {
        var q = StrapSignal()
        for i in 0..<6 { q.add(tNs: UInt64(i) * s, hr: 74, hasRR: true, contactFlag: false) }   // the 09-22 H10 behaviour
        XCTAssertTrue(q.isGood(now: 5 * s))
        XCTAssertEqual(q.status(now: 5 * s), .good)
    }

    func testNoRRIsBad() {
        var q = StrapSignal()
        for i in 0..<6 { q.add(tNs: UInt64(i) * s, hr: 0, hasRR: false, contactFlag: false) }
        XCTAssertFalse(q.isGood(now: 5 * s))
        XCTAssertEqual(q.status(now: 5 * s), .noRR)
    }

    func testSignalGoesStaleWithoutPackets() {
        var q = StrapSignal()
        for i in 0..<6 { q.add(tNs: UInt64(i) * s, hr: 74, hasRR: true, contactFlag: true) }
        XCTAssertTrue(q.isGood(now: 6 * s))
        XCTAssertFalse(q.isGood(now: 12 * s))          // nothing for > 5 s
        XCTAssertEqual(q.status(now: 12 * s), .noData)
    }

    func testImplausibleHeartRateIsBad() {
        var q = StrapSignal()
        for i in 0..<6 { q.add(tNs: UInt64(i) * s, hr: 250, hasRR: true, contactFlag: true) }
        XCTAssertFalse(q.isGood(now: 5 * s))
    }

    func testNeedsThreeRRPacketsInTheWindow() {
        var q = StrapSignal()
        q.add(tNs: 0, hr: 74, hasRR: true, contactFlag: true)
        q.add(tNs: 1 * s, hr: 74, hasRR: true, contactFlag: true)
        XCTAssertFalse(q.isGood(now: 1 * s))
        q.add(tNs: 2 * s, hr: 74, hasRR: true, contactFlag: true)
        XCTAssertTrue(q.isGood(now: 2 * s))
        XCTAssertEqual(StrapSignal().status(now: 0), .noData)
    }
}
