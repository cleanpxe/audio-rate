import XCTest
@testable import AudioRateCore

/// One count round: the tally and the 15 s clock share one start instant (the moment the tap button is on screen), and
/// every tap is timed by its own touch time on the same monotonic clock, not by when the app got round to handling it.
final class TapRoundTests: XCTestCase {
    func testTapAtRoundStartCounts() {
        var r = TapRound(startS: 500.0)
        XCTAssertTrue(r.tap(atUptime: 500.0))            // t = 0.0 s
        XCTAssertEqual(r.tally.count, 1)
    }

    func testTapBeforeTheStartDoesNotCount() {
        var r = TapRound(startS: 500.0)
        XCTAssertFalse(r.tap(atUptime: 499.99))
        XCTAssertEqual(r.tally.count, 0)
    }

    func testClockAndTallyShareTheStart() {
        var r = TapRound(startS: 100.0)
        XCTAssertEqual(r.remainingS(atUptime: 100.0), 15, accuracy: 1e-9)
        XCTAssertEqual(r.remainingS(atUptime: 106.5), 8.5, accuracy: 1e-9)
        XCTAssertFalse(r.isOver(atUptime: 114.99))
        XCTAssertTrue(r.isOver(atUptime: 115.0))
        XCTAssertEqual(r.remainingS(atUptime: 120.0), 0)
        XCTAssertTrue(r.tap(atUptime: 114.99))           // the last instant of the round counts
        XCTAssertFalse(r.tap(atUptime: 115.0))           // the round is over
        XCTAssertEqual(r.tally.count, 1)
    }

    /// Taps handed over late and together (a stalled main thread delivers queued touches in one burst) count by their
    /// own touch times: 1.3 s apart is three beats, not one tap and two double touches.
    func testTapsCountByTouchTimeNotDeliveryTime() {
        var r = TapRound(startS: 10.0)
        for touch in [10.0, 11.3, 12.6] { XCTAssertTrue(r.tap(atUptime: touch)) }
        XCTAssertEqual(r.tally.count, 3)
        XCTAssertFalse(r.tap(atUptime: 12.7))            // a real double touch is still one tap
        XCTAssertEqual(r.tally.count, 3)
    }

    /// DEBUG `-demoSpeed`: the round runs `speed` times faster on the same clock.
    func testSpeedScalesTheRound() {
        var r = TapRound(startS: 0, speed: 20)
        XCTAssertEqual(r.remainingS(atUptime: 0.5), 5, accuracy: 1e-9)
        XCTAssertTrue(r.isOver(atUptime: 0.75))
        XCTAssertTrue(r.tap(atUptime: 0.0))
        XCTAssertTrue(r.tap(atUptime: 0.7))
        XCTAssertFalse(r.tap(atUptime: 0.75))
        XCTAssertEqual(r.tally.count, 2)
    }

    /// The view pulses the button and the tally when `tap(atUptime:)` returns true, and only then. The signal must fire
    /// exactly once per counted tap and never for an ignored one, and match the tally step for step.
    func testCountedSignalFiresOncePerCountedTap() {
        var r = TapRound(startS: 0)
        var signals = 0
        // 0.25 s apart: all count; a double touch, a tap before the start and one after the end do not.
        let touches: [(Double, Bool)] = [(0.0, true), (0.25, true), (0.30, false), (0.50, true), (0.75, true),
                                         (-0.1, false), (1.0, true), (15.0, false)]
        for (t, counts) in touches {
            let before = r.tally.count
            let counted = r.tap(atUptime: t)
            if counted { signals += 1 }
            XCTAssertEqual(counted, counts, "touch at \(t)")
            XCTAssertEqual(r.tally.count - before, counted ? 1 : 0, "touch at \(t)")
        }
        XCTAssertEqual(signals, 5)
        XCTAssertEqual(r.tally.count, signals)
    }

    /// A touch that landed inside the round but is handled after the clock ran out (the view keeps taking touches
    /// until it reports the tally) counts by its own time; a touch stamped at or after the end never counts, however
    /// soon it is handled.
    func testTouchStampedInsideTheRoundCountsAfterTheClockRanOut() {
        var r = TapRound(startS: 200.0)
        XCTAssertTrue(r.tap(atUptime: 213.0))
        XCTAssertTrue(r.isOver(atUptime: 215.05))        // the countdown has ended ...
        XCTAssertTrue(r.tap(atUptime: 214.6))            // ... and a touch from 14.6 s is only now delivered
        XCTAssertFalse(r.tap(atUptime: 215.0))           // stamped at the end
        XCTAssertFalse(r.tap(atUptime: 215.04))          // stamped after the end, inside the delivery grace
        XCTAssertEqual(r.tally.count, 2)
    }
}
