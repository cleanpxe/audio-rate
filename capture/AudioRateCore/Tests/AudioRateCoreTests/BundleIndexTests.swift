import XCTest
@testable import AudioRateCore

final class BundleIndexTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func bundle(_ name: String, metadata: [String: Any]?, files: [String] = []) throws -> URL {
        let b = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        if let md = metadata { try JSONSerialization.data(withJSONObject: md).write(to: b.appendingPathComponent("metadata.json")) }
        for f in files { try Data(count: 1000).write(to: b.appendingPathComponent(f)) }
        return b
    }

    private let recorded: [String: Any] = [
        "schema_version": 3, "created_at": "2026-09-29T15:01:30Z", "faults": [],
        "audio": ["file": "audio_A.wav", "duration_s": 230.0, "dropouts": 0],
        "session": ["participant_code": "TEST", "phone_role": "A"],
        "events": ["count": 27, "aborted": false], "ended_by": "user", "strap": ["disconnects": 0],
    ]

    func testScanClassifiesAndSortsNewestFirst() throws {
        try bundle("TEST_2026-09-29_100130", metadata: recorded, files: ["audio_A.wav", "ready.json", "checksums.sha256"])
        try bundle("TEST_2026-09-24_103356", metadata: ["schema_version": 2, "faults": [], "audio": ["duration_s": 614.5]], files: ["audio_A.wav"])
        try bundle("TEST_2026-09-23_090553", metadata: ["faults": [["code": "session_sample_rate", "message": "x"]], "audio": NSNull()])
        try bundle("TEST_2026-09-23_090439", metadata: nil)
        try bundle("junk", metadata: nil)
        let rows = BundleIndex.scan(root: root)
        XCTAssertEqual(rows.map(\.folder), ["TEST_2026-09-29_100130", "TEST_2026-09-24_103356", "TEST_2026-09-23_090553", "TEST_2026-09-23_090439"])
        XCTAssertEqual(rows.map(\.status), [.complete, .incomplete, .blocked, .empty])
        XCTAssertEqual(rows[0].participantCode, "TEST")
        XCTAssertEqual(rows[0].durationS, 230)
        XCTAssertEqual(rows[0].events, 27)
        XCTAssertEqual(rows[0].hasStrap, true)
        let mdSize = Int64(try Data(contentsOf: root.appendingPathComponent("TEST_2026-09-29_100130/metadata.json")).count)
        XCTAssertEqual(rows[0].sizeBytes, 3000 + mdSize)
        XCTAssertFalse(rows[0].aborted)
    }

    func testAbortedFlagAndParticipantFromFolder() throws {
        var md = recorded; md["events"] = ["count": 5, "aborted": true]; md["session"] = NSNull()
        try bundle("P07_2026-10-02_140000", metadata: md, files: ["audio_A.wav", "ready.json"])
        let r = BundleIndex.scan(root: root)[0]
        XCTAssertTrue(r.aborted); XCTAssertEqual(r.participantCode, "P07")
    }

    func testUnusedPreparedFolderIsRecognised() throws {
        let prepared = try bundle("TEST_2026-09-29_110000", metadata: ["faults": [], "audio": NSNull()])
        let blocked = try bundle("TEST_2026-09-29_110100", metadata: ["faults": [["code": "mode", "message": "x"]], "audio": NSNull()])
        let recordedB = try bundle("TEST_2026-09-29_110200", metadata: recorded, files: ["audio_A.wav"])
        XCTAssertTrue(BundleIndex.isUnusedPrepared(prepared))
        XCTAssertFalse(BundleIndex.isUnusedPrepared(blocked))
        XCTAssertFalse(BundleIndex.isUnusedPrepared(recordedB))
    }

    func testDeleteOnlyValidFoldersInsideTheRoot() throws {
        let b = try bundle("TEST_2026-09-29_100130", metadata: recorded, files: ["audio_A.wav"])
        let junk = try bundle("junk", metadata: nil)
        XCTAssertThrowsError(try BundleIndex.delete(junk, root: root))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("TEST_2026-09-29_100130")
        XCTAssertThrowsError(try BundleIndex.delete(outside, root: root))
        try BundleIndex.delete(b, root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: junk.path))
    }

    func testMissingRootIsEmpty() {
        XCTAssertEqual(BundleIndex.scan(root: root.appendingPathComponent("nope")), [])
    }

    // ---- Record bar text ----
    private func pre(_ fails: [String]) -> [PreflightItem] {
        ["readbacks", "strap", "battery", "storage", "bluetooth", "reference"].map {
            PreflightItem(id: $0, title: $0, state: fails.contains($0) ? .fail : .pass, detail: "")
        }
    }
    func testRecordReadinessText() {
        XCTAssertEqual(RecordReadiness.missing(sessionValid: false, strapDone: false, checksRan: false, preflight: []), ["session", "strap"])
        XCTAssertEqual(RecordReadiness.missing(sessionValid: true, strapDone: true, checksRan: false, preflight: []), ["checks"])
        XCTAssertEqual(RecordReadiness.missing(sessionValid: true, strapDone: true, checksRan: true, preflight: pre(["bluetooth", "reference"])), ["2 ticks"])
        XCTAssertEqual(RecordReadiness.missing(sessionValid: true, strapDone: true, checksRan: true, preflight: pre(["strap", "battery", "reference"])), ["strap contact", "battery", "1 tick"])
        XCTAssertEqual(RecordReadiness.missing(sessionValid: true, strapDone: true, checksRan: true, preflight: pre(["readbacks"])), ["readbacks"])
        XCTAssertEqual(RecordReadiness.label([]), "Record")
        XCTAssertEqual(RecordReadiness.label(["strap", "2 ticks"]), "Record · strap, 2 ticks to go")
    }
}
