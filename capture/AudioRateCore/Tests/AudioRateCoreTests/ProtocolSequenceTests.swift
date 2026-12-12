import XCTest
@testable import AudioRateCore

final class ProtocolSequenceTests: XCTestCase {
    func testRunbookOrderWithTwoStagesAndBoutRPE() {
        var p = ProtocolSequence()
        var got: [String] = []
        for _ in 0..<5 { got.append(p.next()!) }
        XCTAssertEqual(got, ["rest_start", "ref_start", "sync_start", "practice_start", "warmup_start"])
        XCTAssertFalse(p.rpeAvailable)
        XCTAssertEqual(p.next(), "stage_1_start"); XCTAssertTrue(p.inStages); XCTAssertTrue(p.rpeAvailable)
        XCTAssertEqual(p.rpe(), "rpe_1")
        XCTAssertEqual(p.nextLabel, "stage_2_start")
        XCTAssertEqual(p.next(), "stage_2_start"); XCTAssertEqual(p.rpe(), "rpe_2")
        XCTAssertTrue(p.canEndStages)
        XCTAssertEqual(p.endStages(), "recovery1_start"); XCTAssertFalse(p.inStages); XCTAssertFalse(p.rpeAvailable)
        XCTAssertEqual(p.next(), "bout_start"); XCTAssertTrue(p.inBout); XCTAssertTrue(p.rpeAvailable)
        XCTAssertEqual(p.rpe(), "rpe_bout_1"); XCTAssertEqual(p.rpe(), "rpe_bout_2")
        XCTAssertEqual(p.next(), "recovery2_start"); XCTAssertFalse(p.rpeAvailable)
        XCTAssertEqual(p.next(), "session_end"); XCTAssertTrue(p.isEnded)
        XCTAssertNil(p.next()); XCTAssertNil(p.nextLabel)
        XCTAssertEqual(p.stageCount, 2)
    }
    func testRPEBeforeStagesIsNil() {
        var p = ProtocolSequence()
        XCTAssertNil(p.rpe()); XCTAssertNil(p.endStages()); XCTAssertFalse(p.canEndStages)
    }
    func testVocabulary() {
        for l in ["recording_start", "rest_start", "ref_start", "sync_start", "undo", "knock", "clap", "practice_start", "warmup_start", "stage_3_start", "rpe_3", "recovery1_start", "bout_start", "rpe_bout_4", "recovery2_start", "session_end", "speech", "note", "aborted", "pulse_count", "rest_end"] {
            XCTAssertTrue(ProtocolSequence.isKnown(l), l)
        }
        for l in ["stage_start", "rpe", "Stage_1_start", "hello", ""] { XCTAssertFalse(ProtocolSequence.isKnown(l), l) }
        XCTAssertEqual(ProtocolSequence.freeLabels, ["knock", "clap", "speech", "note", "aborted", "pulse_count", "rest_end"])
    }
}
