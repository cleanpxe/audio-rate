import XCTest
@testable import AudioRateCore

final class SessionMetadataTests: XCTestCase {
    private func sample() -> SessionMetadata {
        SessionMetadata(appVersion: "0.1", createdAt: Date(timeIntervalSince1970: 1_790_000_000),
                        bundleIdLocal: "TEST_2026-09-23_141502",
                        readbacks: CaptureReadbacksTests.allGood, faults: [])
    }

    func testDefaultsAreNullBeforeRecording() throws {
        let json = String(decoding: try SessionMetadata.encoder().encode(sample()), as: UTF8.self)
        XCTAssertTrue(json.contains("\"schema_version\" : 3"))
        XCTAssertTrue(json.contains("\"audio\" : null"))
        XCTAssertTrue(json.contains("\"audio_anchor\" : null"))
        XCTAssertTrue(json.contains("\"ended_by\" : null"))
        XCTAssertTrue(json.contains("\"error\" : null"))
        XCTAssertTrue(json.contains("\"bundle_id_local\""))
        XCTAssertTrue(json.contains("\"created_at\" : \"2026-"))
    }

    func testKeysAreSorted() throws {
        let json = String(decoding: try SessionMetadata.encoder().encode(sample()), as: UTF8.self)
        let a = json.range(of: "\"app_version\"")!.lowerBound
        let r = json.range(of: "\"readbacks\"")!.lowerBound
        let s = json.range(of: "\"schema_version\"")!.lowerBound
        XCTAssertLessThan(a, r); XCTAssertLessThan(r, s)
    }

    func testRoundTripWithAudioSection() throws {
        var m = sample()
        m.audioAnchor = AudioAnchor(hostTimeNs: 1, sampleTime: 2, sampleRate: 16000, systemUptimeS: 3)
        m.audio = AudioSummary(file: "audio_A.wav", framesWritten: 960_000, durationS: 60, buffers: 235, dropouts: 0, clippedSamples: 0)
        m.endedBy = .routeChange
        m.error = nil
        let data = try SessionMetadata.encoder().encode(m)
        let back = try SessionMetadata.decoder().decode(SessionMetadata.self, from: data)
        XCTAssertEqual(back, m)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"ended_by\" : \"route_change\""))
    }

    func testWriteAndReadFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("md-\(UUID().uuidString).json")
        try sample().write(to: url)
        XCTAssertEqual(try SessionMetadata.read(from: url), sample())
    }

    func testCaptureErrorDescriptions() {
        XCTAssertEqual(CaptureError.permissionDenied.description, "microphone permission denied")
        let faults = [CaptureFault(code: "mode", message: "session mode X ≠ Y")]
        XCTAssertEqual(CaptureError.readbacksFailed(faults).description, "readbacks failed: session mode X ≠ Y")
    }
}
