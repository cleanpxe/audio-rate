import XCTest
@testable import AudioRateCore

final class SkipAndRouteTests: XCTestCase {
    private let s = UInt64(1_000_000_000)

    func testSkipTargetsAreForwardOnly() {
        var r = RunbookState()
        XCTAssertEqual(r.skipTargets, ["recovery1_start", "bout_start", "recovery2_start", "session_end"])
        r.next(at: 1 * s)                                    // rest
        r.skip(to: "bout_start", at: 2 * s)
        XCTAssertTrue(r.sequence.inBout)
        XCTAssertEqual(r.skipTargets, ["recovery2_start", "session_end"])
        XCTAssertEqual(r.rpe(at: 3 * s)?.label, "rpe_bout_1")
        XCTAssertEqual(r.nextTitle, "Recovery 2")
    }

    func testEndSessionFromRestFinishesTheRunbook() {
        var r = RunbookState()
        r.next(at: 1 * s)
        XCTAssertEqual(r.skip(to: "session_end", at: 60 * s)?.label, "session_end")
        XCTAssertTrue(r.sequence.isEnded)
        XCTAssertNil(r.nextTitle)
        XCTAssertEqual(r.skipTargets, [])
        XCTAssertEqual(r.timeline().last?.title, "End")
        r.undo()                                             // a jump is an ordinary mark
        XCTAssertEqual(r.currentStep?.label, "rest_start")
        XCTAssertFalse(r.sequence.isEnded)
    }

    func testSkipFromStagesToRecoveryOne() {
        var r = RunbookState()
        for i in 1...5 { r.next(at: UInt64(i) * s) }
        r.next(at: 10 * s); r.next(at: 11 * s)              // stages 1, 2
        XCTAssertEqual(r.skip(to: "recovery1_start", at: 12 * s)?.label, "recovery1_start")
        XCTAssertFalse(r.sequence.inStages)
        XCTAssertEqual(r.nextTitle, "Drift bout")
        XCTAssertEqual(r.sequence.stageCount, 2)
    }

    func testBackwardOrUnknownSkipIsRefused() {
        var r = RunbookState()
        r.skip(to: "recovery2_start", at: 1 * s)
        XCTAssertNil(r.skip(to: "bout_start", at: 2 * s))
        XCTAssertNil(r.skip(to: "rest_start", at: 2 * s))
        XCTAssertEqual(r.marks.count, 1)
    }

    func testRouteChangePolicy() {
        XCTAssertFalse(RouteChangePolicy.shouldStop(originalPort: "MicrophoneBuiltIn", newPort: "MicrophoneBuiltIn"))
        XCTAssertTrue(RouteChangePolicy.shouldStop(originalPort: "MicrophoneBuiltIn", newPort: "MicrophoneWired"))
        XCTAssertTrue(RouteChangePolicy.shouldStop(originalPort: "MicrophoneBuiltIn", newPort: "BluetoothHFP"))
        XCTAssertTrue(RouteChangePolicy.shouldStop(originalPort: "MicrophoneWired", newPort: nil))
        XCTAssertEqual(RouteChangePolicy.reasonName(4), "override")
        XCTAssertEqual(RouteChangePolicy.reasonName(2), "old device unavailable")
        XCTAssertEqual(RouteChangePolicy.reasonName(99), "reason 99")
    }
}
