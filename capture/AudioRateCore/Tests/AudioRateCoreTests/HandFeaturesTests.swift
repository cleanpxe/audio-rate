import XCTest
@testable import AudioRateCore

final class HandFeaturesTests: XCTestCase {
    private struct Case: Decodable {
        let name: String
        let fb: Double?
        let rate: Int
        let first8: [Int]
        let sum: Int
        let sum_squares: Int
        let breaths_per_min: Double?
        let modulation_db: Double?
        let centroid_hz: Double?
        let high_band_dbfs: Double?
    }
    private struct Fixture: Decodable { let cases: [Case] }

    private func fixtureCases() throws -> [Case] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "hand_synthetic", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).cases
    }

    /// The fixture's formula: a 32-bit LCG (seed 1, advanced before each sample) times a sine-modulated amplitude,
    /// rounded half to even, exactly as the Python snippet that wrote `hand_synthetic.json`.
    static func synthetic(fb: Double?, rate: Int) -> [Int16] {
        guard let fb else { return [Int16](repeating: 0, count: 10 * rate) }
        var s: UInt32 = 1
        return (0..<(10 * rate)).map { n in
            s = s &* 1664525 &+ 1013904223
            let u = Double(s) / 2147483648 - 1
            let v = 3000 * (1 + 0.8 * sin(2 * Double.pi * fb * Double(n) / Double(rate))) * u
            return Int16(v.rounded(.toNearestOrEven))
        }
    }

    private static func close(_ a: Double, _ b: Double?, rel: Double) -> Bool {
        guard let b else { return a.isNaN }
        if a.isNaN { return false }
        return abs(a - b) <= rel * abs(b)
    }

    func testMatchesPythonOnSyntheticWindows() throws {
        let cases = try fixtureCases()
        XCTAssertEqual(cases.count, 5)
        for c in cases {
            let pcm = Self.synthetic(fb: c.fb, rate: c.rate)
            // Generator self-check: the Swift samples are the Python samples.
            XCTAssertEqual(pcm.prefix(8).map(Int.init), c.first8, c.name)
            XCTAssertEqual(pcm.reduce(0) { $0 + Int($1) }, c.sum, c.name)
            XCTAssertEqual(pcm.reduce(0) { $0 + Int($1) * Int($1) }, c.sum_squares, c.name)

            let m = try HandFeatures.extract(pcm: pcm, sampleRate: c.rate)
            if let bpm = c.breaths_per_min { XCTAssertEqual(m.breathsPerMin, bpm, c.name) } else { XCTAssertTrue(m.breathsPerMin.isNaN, c.name) }
            XCTAssertTrue(Self.close(m.modulationDb, c.modulation_db, rel: 1e-6), "\(c.name) modulation \(m.modulationDb) vs \(String(describing: c.modulation_db))")
            XCTAssertTrue(Self.close(m.centroidHz, c.centroid_hz, rel: 1e-6), "\(c.name) centroid \(m.centroidHz) vs \(String(describing: c.centroid_hz))")
            XCTAssertTrue(Self.close(m.highBandDbfs, c.high_band_dbfs, rel: 1e-6), "\(c.name) high band \(m.highBandDbfs) vs \(String(describing: c.high_band_dbfs))")
        }
    }

    func testSilenceGivesNoBreathingRate() throws {
        for rate in [48000, 16000] {
            let m = try HandFeatures.extract(pcm: [Int16](repeating: 0, count: 10 * rate), sampleRate: rate)
            XCTAssertTrue(m.breathsPerMin.isNaN)
            XCTAssertTrue(m.centroidHz.isNaN)
            XCTAssertEqual(m.modulationDb, 0)          // every frame level is at the -120 dB floor
            XCTAssertEqual(m.highBandDbfs, -120, accuracy: 1e-12)
        }
    }

    func testRejectsUnsupportedRate() {
        XCTAssertThrowsError(try HandFeatures.extract(pcm: [Int16](repeating: 0, count: 441000), sampleRate: 44100)) {
            XCTAssertEqual($0 as? HandFeaturesError, .unsupportedRate(44100))
        }
    }

    func testRejectsWrongLength() {
        XCTAssertThrowsError(try HandFeatures.extract(pcm: [Int16](repeating: 0, count: 479_999), sampleRate: 48000)) {
            XCTAssertEqual($0 as? HandFeaturesError, .wrongLength(479_999))
        }
        XCTAssertThrowsError(try HandFeatures.extract(pcm: [Int16](repeating: 0, count: 480_000), sampleRate: 16000)) {
            XCTAssertEqual($0 as? HandFeaturesError, .wrongLength(480_000))
        }
    }

    func testExtractIsFastEnough() throws {
        let pcm = Self.synthetic(fb: 0.4, rate: 48000)
        _ = try HandFeatures.extract(pcm: pcm, sampleRate: 48000)   // warm the cached plan
        var worst = 0.0
        measure {
            let t0 = Date()
            _ = try? HandFeatures.extract(pcm: pcm, sampleRate: 48000)
            worst = max(worst, Date().timeIntervalSince(t0))
        }
        print("HandFeatures.extract 48 kHz window: worst \(String(format: "%.4f", worst)) s")
        XCTAssertLessThan(worst, 0.25)
    }

    // MARK: - Real bundle parity (participant data; skipped unless both env vars are set)

    /// Byte offset and length of the `data` chunk of a mono PCM16 WAV, and its sample rate.
    static func wavLayout(_ fh: FileHandle) throws -> (rate: Int, dataOffset: UInt64, dataBytes: UInt64) {
        func le(_ d: Data, _ at: Int, _ n: Int) -> UInt64 { (0..<n).reduce(UInt64(0)) { $0 | UInt64(d[d.startIndex + at + $1]) << (8 * UInt64($1)) } }
        try fh.seek(toOffset: 0)
        let head = try XCTUnwrap(try fh.read(upToCount: 12))
        XCTAssertEqual(String(decoding: head.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: head.suffix(4), as: UTF8.self), "WAVE")
        var offset: UInt64 = 12, rate = 0
        while true {
            try fh.seek(toOffset: offset)
            let ch = try XCTUnwrap(try fh.read(upToCount: 8))
            guard ch.count == 8 else { throw XCTSkip("no data chunk") }
            let id = String(decoding: ch.prefix(4), as: UTF8.self), size = le(ch, 4, 4)
            if id == "fmt " {
                let fmt = try XCTUnwrap(try fh.read(upToCount: 16))
                XCTAssertEqual(le(fmt, 0, 2), 1)       // PCM
                XCTAssertEqual(le(fmt, 2, 2), 1)       // mono
                XCTAssertEqual(le(fmt, 14, 2), 16)     // 16-bit
                rate = Int(le(fmt, 4, 4))
            } else if id == "data" {
                return (rate, offset + 8, size)
            }
            offset += 8 + size + (size & 1)
        }
    }

    func testBundleParity() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["AUDIORATE_DEMO_BUNDLE"], let ref = env["AUDIORATE_DEMO_REF"] else {
            throw XCTSkip("AUDIORATE_DEMO_BUNDLE / AUDIORATE_DEMO_REF not set")
        }
        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: bundle).appendingPathComponent("audio_A.wav"))
        defer { try? fh.close() }
        let (rate, dataOffset, dataBytes) = try Self.wavLayout(fh)

        let text = try String(contentsOfFile: URL(fileURLWithPath: ref).appendingPathComponent("windows.csv").path, encoding: .utf8)
        var lines = text.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        let header = lines.removeFirst()
        func col(_ name: String) throws -> Int { try XCTUnwrap(header.firstIndex(of: name), name) }
        let iStart = try col("start"), iBpm = try col("breaths_per_min"), iMod = try col("modulation_db")
        let iCen = try col("centroid_hz"), iHigh = try col("high_band_dbfs")
        // Python writes NaN as an empty cell or as `nan` (repr); both mean not found.
        func value(_ s: String) -> Double? { Double(s).flatMap { $0.isNaN ? nil : $0 } }

        var windows = 0, bpmMiss = 0, modMiss = 0, cenMiss = 0, highMiss = 0
        var worstMod = 0.0, worstCen = 0.0, worstHigh = 0.0
        func rel(_ a: Double, _ b: Double?) -> Double {
            guard let b else { return a.isNaN ? 0 : .infinity }
            if a.isNaN { return .infinity }
            return a == b ? 0 : abs(a - b) / abs(b)
        }
        for row in lines {
            let start = try XCTUnwrap(Double(row[iStart]))
            let first = Int((start * Double(rate)).rounded())
            let byteAt = dataOffset + UInt64(first) * 2, byteCount = 10 * rate * 2
            XCTAssertLessThanOrEqual(UInt64(first) * 2 + UInt64(byteCount), dataBytes)
            try fh.seek(toOffset: byteAt)
            let data = try XCTUnwrap(try fh.read(upToCount: byteCount))
            XCTAssertEqual(data.count, byteCount)
            // WAV PCM16 is little-endian, as is every Apple platform this runs on.
            let pcm = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            let m = try HandFeatures.extract(pcm: pcm, sampleRate: rate)
            windows += 1

            let bpmRef = value(row[iBpm])
            let bpmSame = bpmRef.map { m.breathsPerMin == $0 } ?? m.breathsPerMin.isNaN
            if !bpmSame { bpmMiss += 1; print("breathing-rate miss in the window starting at \(start) s") }
            let (rm, rc, rh) = (rel(m.modulationDb, value(row[iMod])), rel(m.centroidHz, value(row[iCen])), rel(m.highBandDbfs, value(row[iHigh])))
            if rm > 1e-6 { modMiss += 1 }
            if rc > 1e-6 { cenMiss += 1 }
            if rh > 1e-6 { highMiss += 1 }
            worstMod = max(worstMod, rm); worstCen = max(worstCen, rc); worstHigh = max(worstHigh, rh)
        }
        print("""
            HandFeatures bundle parity: \(windows) windows; breathing rate identical in \(windows - bpmMiss) \
            (\(String(format: "%.2f", 100 * Double(windows - bpmMiss) / Double(max(windows, 1)))) %), misses \(bpmMiss); \
            >1e-6 relative misses: modulation \(modMiss), centroid \(cenMiss), high band \(highMiss); \
            max relative error: modulation \(worstMod), centroid \(worstCen), high band \(worstHigh)
            """)
        XCTAssertGreaterThan(windows, 0)
        XCTAssertGreaterThanOrEqual(Double(windows - bpmMiss), 0.99 * Double(windows))
        XCTAssertEqual(modMiss, 0)
        XCTAssertEqual(cenMiss, 0)
        XCTAssertEqual(highMiss, 0)
    }
}
