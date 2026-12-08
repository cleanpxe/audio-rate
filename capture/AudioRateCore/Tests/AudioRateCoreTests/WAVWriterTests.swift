import XCTest
@testable import AudioRateCore

final class WAVWriterTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("wav-\(UUID().uuidString).wav")
    }

    private func le32(_ d: Data, _ offset: Int) -> UInt32 {
        UInt32(d[offset]) | UInt32(d[offset + 1]) << 8 | UInt32(d[offset + 2]) << 16 | UInt32(d[offset + 3]) << 24
    }
    private func le16(_ d: Data, _ offset: Int) -> UInt16 {
        UInt16(d[offset]) | UInt16(d[offset + 1]) << 8
    }

    func testHeaderLayoutForFourMonoFrames() {
        let h = WAVWriter.header(sampleRate: 16000, channels: 1, dataBytes: 8)
        XCTAssertEqual(h.count, 44)
        XCTAssertEqual(String(decoding: h[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(le32(h, 4), 36 + 8)
        XCTAssertEqual(String(decoding: h[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(String(decoding: h[12..<16], as: UTF8.self), "fmt ")
        XCTAssertEqual(le32(h, 16), 16)          // fmt chunk size
        XCTAssertEqual(le16(h, 20), 1)           // PCM
        XCTAssertEqual(le16(h, 22), 1)           // channels
        XCTAssertEqual(le32(h, 24), 16000)       // sample rate
        XCTAssertEqual(le32(h, 28), 32000)       // byte rate
        XCTAssertEqual(le16(h, 32), 2)           // block align
        XCTAssertEqual(le16(h, 34), 16)          // bits per sample
        XCTAssertEqual(String(decoding: h[36..<40], as: UTF8.self), "data")
        XCTAssertEqual(le32(h, 40), 8)
    }

    func testWriteFourFramesThenClosePatchesSizes() throws {
        let url = tempURL()
        let w = try WAVWriter(url: url, sampleRate: 16000)
        try w.append([0, 1, -1, 32767])
        try w.close()
        let d = try Data(contentsOf: url)
        XCTAssertEqual(d.count, 52)
        XCTAssertEqual(le32(d, 4), 44)
        XCTAssertEqual(le32(d, 40), 8)
        XCTAssertEqual(Array(d[44..<52]), [0x00, 0x00, 0x01, 0x00, 0xff, 0xff, 0xff, 0x7f])
        XCTAssertEqual(w.framesWritten, 4)
        XCTAssertTrue(w.isClosed)
    }

    func testImmediateCloseIsValidEmptyWAV() throws {
        let url = tempURL()
        let w = try WAVWriter(url: url, sampleRate: 16000)
        try w.close()
        let d = try Data(contentsOf: url)
        XCTAssertEqual(d.count, 44)
        XCTAssertEqual(le32(d, 4), 36)
        XCTAssertEqual(le32(d, 40), 0)
    }

    func testCloseTwiceIsHarmless() throws {
        let w = try WAVWriter(url: tempURL(), sampleRate: 16000)
        try w.close()
        XCTAssertNoThrow(try w.close())
    }

    func testClampEdges() {
        XCTAssertEqual(Int16Conversion.clamp(-2), -32768)
        XCTAssertEqual(Int16Conversion.clamp(-1), -32767)
        XCTAssertEqual(Int16Conversion.clamp(0), 0)
        XCTAssertEqual(Int16Conversion.clamp(0.5), 16384)
        XCTAssertEqual(Int16Conversion.clamp(1), 32767)
        XCTAssertEqual(Int16Conversion.clamp(2), 32767)
    }

    func testConvertCountsClippedSamples() {
        let floats: [Float] = [-2, -1, 0, 0.5, 1, 2, 1.0001]
        let result = floats.withUnsafeBufferPointer { Int16Conversion.convert($0) }
        XCTAssertEqual(result.samples, [-32768, -32767, 0, 16384, 32767, 32767, 32767])
        XCTAssertEqual(result.clipped, 5)   // ±1.0 itself is the rail (since 2026-10-14), not only beyond it
    }

    func testSamplesPinnedAtTheRailsCountAsClipped() {
        // P03, 2026-10-14: the EarPods' converter saturates AT full scale — the WAV held −32767 and +32766 by the
        // hundred thousand while the old "beyond ±1.0" counter stayed at 0.
        let top: Float = 32766.0 / 32767.0, below: Float = 32765.0 / 32767.0
        let floats: [Float] = [-1, top, -top, below, -below, 0.3]
        let result = floats.withUnsafeBufferPointer { Int16Conversion.convert($0) }
        XCTAssertEqual(result.samples, [-32767, 32766, -32766, 32765, -32765, 9830])
        XCTAssertEqual(result.clipped, 3)
        XCTAssertEqual(Int16Conversion.railMagnitude, 32766)
    }
}
