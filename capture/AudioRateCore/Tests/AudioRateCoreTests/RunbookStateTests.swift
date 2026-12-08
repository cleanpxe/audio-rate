import XCTest
@testable import AudioRateCore

final class RunbookStateTests: XCTestCase {
    private let s = UInt64(1_000_000_000)

    func testStepInfo() {
        XCTAssertEqual(ProtocolStep.info(for: "rest_start")?.plannedS, 300)
        XCTAssertEqual(ProtocolStep.info(for: "ref_start")?.plannedS, 66)
        XCTAssertEqual(ProtocolStep.info(for: "stage_4_start")?.title, "Stage 4")
        XCTAssertEqual(ProtocolStep.info(for: "stage_4_start")?.plannedS, 210)
        XCTAssertEqual(ProtocolStep.info(for: "bout_start")?.rpeEveryS, 300)
        XCTAssertEqual(ProtocolStep.info(for: "sync_start")?.kind, .sync)
        XCTAssertNil(ProtocolStep.info(for: "knock"))
        XCTAssertTrue(ProtocolStep.info(for: "sync_start")!.instruction.contains("holding it"))
    }

    func testNextUndoRevertsTheSequenceAndChains() {
        var r = RunbookState()
        r.next(at: 1 * s)                   // rest
        r.next(at: 2 * s)                   // ref
        r.next(at: 3 * s)                   // sync
        XCTAssertEqual(r.sequence.nextLabel, "practice_start")
        XCTAssertEqual(r.undo()?.label, "sync_start")
        XCTAssertEqual(r.sequence.nextLabel, "sync_start")
        XCTAssertEqual(r.undo()?.label, "ref_start")
        XCTAssertEqual(r.currentStep?.label, "rest_start")
        XCTAssertEqual(r.marks.map(\.label), ["rest_start"])
    }

    func testUndoOfAStrayStageAndDuplicateRPE() {
        var r = RunbookState()
        for i in 1...5 { r.next(at: UInt64(i) * s) }       // … warmup
        r.next(at: 10 * s)                                    // stage 1
        r.next(at: 11 * s)                                    // stage 2 by mistake
        r.undo()
        XCTAssertEqual(r.sequence.stageCount, 1)
        XCTAssertEqual(r.rpe(at: 200 * s)?.label, "rpe_1")
        XCTAssertEqual(r.rpe(at: 201 * s)?.label, "rpe_1")   // accidental second press…
        r.undo()                                               // …undone
        XCTAssertEqual(r.marks.filter { $0.label == "rpe_1" }.count, 1)
    }

    func testFreeMarksAreUndoableButDoNotMoveTheSequence() {
        var r = RunbookState()
        r.next(at: 1 * s); r.next(at: 2 * s); r.next(at: 3 * s)     // sync step
        r.free("knock", note: nil, at: 4 * s)
        XCTAssertEqual(r.syncStatus.knock, true); XCTAssertEqual(r.syncStatus.clap, false)
        r.undo()
        XCTAssertEqual(r.syncStatus.knock, false)
        XCTAssertEqual(r.currentStep?.label, "sync_start")
        XCTAssertNil(RunbookState().undoLabel)
        XCTAssertEqual(r.undoLabel, "sync_start")
    }

    func testTimersAndRPEDue() {
        var r = RunbookState()
        for i in 1...5 { r.next(at: UInt64(i) * s) }
        r.next(at: 100 * s)                                   // stage 1 at 100 s
        XCTAssertEqual(r.elapsedInStep(now: 160 * s)!, 60, accuracy: 1e-9)
        XCTAssertEqual(r.rpeDueIn(now: 160 * s)!, 120, accuracy: 1e-9)   // due at 180 s into the stage
        r.rpe(at: 285 * s)
        XCTAssertNil(r.rpeDueIn(now: 290 * s))                 // taken for this stage
        r.endStages(at: 300 * s); r.next(at: 500 * s)          // recovery 1, bout at 500 s
        XCTAssertEqual(r.rpeDueIn(now: 600 * s)!, 200, accuracy: 1e-9)
        r.rpe(at: 800 * s)
        XCTAssertEqual(r.rpeDueIn(now: 900 * s)!, 200, accuracy: 1e-9)   // next at 1100 s
        XCTAssertNil(RunbookState().elapsedInStep(now: 5 * s))
    }

    func testTimeline() {
        var r = RunbookState()
        r.next(at: 0); r.next(at: 300 * s); r.next(at: 366 * s)
        r.free("knock", note: nil, at: 370 * s); r.free("clap", note: nil, at: 375 * s)
        r.next(at: 380 * s); r.next(at: 560 * s); r.next(at: 740 * s)    // practice, warmup, stage 1
        r.rpe(at: 900 * s)
        let t = r.timeline()
        XCTAssertEqual(t.filter { $0.state == .done }.map(\.title), ["Seated rest", "Reference playback", "Sync impulses", "Practice ride", "Warm-up"])
        XCTAssertEqual(t.first { $0.title == "Seated rest" }?.detail, "5:00")
        XCTAssertEqual(t.first { $0.title == "Sync impulses" }?.detail, "0:14 · knock ✓ clap ✓")
        XCTAssertEqual(t.first { $0.state == .now }?.title, "Stage 1")
        XCTAssertEqual(t.filter { $0.state == .upcoming }.map(\.title), ["Stage 2 · or finish the stages", "Recovery 1", "Drift bout", "Recovery 2", "End"])
        XCTAssertEqual(RunbookState().timeline().filter { $0.state == .upcoming }.first?.title, "Seated rest")
    }

    func testNextTitle() {
        var r = RunbookState()
        XCTAssertEqual(r.nextTitle, "Seated rest")
        for i in 1...5 { r.next(at: UInt64(i) * s) }
        XCTAssertEqual(r.nextTitle, "Stage 1")
    }
}
