import XCTest
@testable import AudioRateCore

final class ChecksumsTests: XCTestCase {
    private func bundle() throws -> URL {
        let b = FileManager.default.temporaryDirectory.appendingPathComponent("TEST_2026-09-24_120000-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: b.appendingPathComponent("audio_A.wav"))
        try Data("x,y\n1,2\n".utf8).write(to: b.appendingPathComponent("events.csv"))
        try Data("{}".utf8).write(to: b.appendingPathComponent("metadata.json"))
        try Data().write(to: b.appendingPathComponent(".DS_Store"))
        return b
    }

    func testSha256MatchesKnownVector() throws {
        let b = try bundle()
        XCTAssertEqual(try Checksums.sha256Hex(of: b.appendingPathComponent("audio_A.wav")),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testChecksumListFormat() throws {
        let b = try bundle()
        let text = try Checksums.writeList(bundle: b, files: ["audio_A.wav", "events.csv"])
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertTrue(text.hasPrefix("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  audio_A.wav\n"))
        XCTAssertEqual(try String(contentsOf: b.appendingPathComponent("checksums.sha256"), encoding: .utf8), text)
    }

    func testManifestListsEveryFileExceptItselfAndDotfiles() throws {
        let b = try bundle()
        _ = try Checksums.writeList(bundle: b, files: ["audio_A.wav", "events.csv", "metadata.json"])
        let m = try HandoffManifest.build(bundle: b, sessionId: "TEST_2026-09-24_120000", audioFile: "audio_A.wav")
        try m.write(to: b)
        XCTAssertEqual(m.schemaVersion, "audiorate-handoff-1"); XCTAssertTrue(m.complete)
        XCTAssertEqual(m.files.map(\.path), ["audio_A.wav", "checksums.sha256", "events.csv", "metadata.json"])
        XCTAssertEqual(m.files[0].sizeBytes, 3)
        XCTAssertEqual(m.files[0].sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let json = try String(contentsOf: b.appendingPathComponent("ready.json"), encoding: .utf8)
        XCTAssertTrue(json.contains("\"schema_version\" : \"audiorate-handoff-1\""))
        XCTAssertTrue(json.contains("\"size_bytes\" : 3"))
        XCTAssertTrue(json.contains("\"session_id\" : \"TEST_2026-09-24_120000\""))
        XCTAssertFalse(json.contains("ready.json\""))
        XCTAssertEqual(try HandoffManifest.build(bundle: b, sessionId: "x", audioFile: "audio_A.wav").files.count, 4)
    }

    func testSchemaThreeSectionsNullThenFilled() throws {
        var m = SessionMetadata(appVersion: "0.1", createdAt: Date(timeIntervalSince1970: 0), bundleIdLocal: "TEST_2026-09-24_120000",
                                readbacks: CaptureReadbacksTests.allGood, faults: [])
        var json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertTrue(json.contains("\"schema_version\" : 3"))
        for k in ["session", "events", "sheet"] { XCTAssertTrue(json.contains("\"\(k)\" : null"), k) }
        m.session = SessionSetup(participantCode: "TEST", phoneRole: .A, placement: .desk, distanceCm: nil, experimenter: "XX", note: "")
        m.events = EventsSummary(file: "events.csv", count: 3, firstLabel: "recording_start", lastLabel: "session_end", aborted: false)
        m.sheet = ["age": .number(24), "stage_w": .array([.number(80), .number(120)]), "stop_rule": .null]
        json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertEqual(try SessionMetadata.decoder().decode(SessionMetadata.self, from: Data(json.utf8)), m)
        XCTAssertEqual(BundlePaths.audioFileName(role: .B), "audio_B.wav")
        XCTAssertEqual(BundlePaths.imuFileName(role: .C), "imu_C.csv")
        XCTAssertEqual(BundlePaths.eventsFileName, "events.csv")
    }
}
