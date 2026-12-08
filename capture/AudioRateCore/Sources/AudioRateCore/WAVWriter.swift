// Streaming canonical 44-byte-header PCM16 WAV writer. The header is written
// with zero sizes at open and patched at close, so a recording interrupted
// mid-way is still a valid file once close() runs.
//
// Float32 → Int16 here is a FORMAT CONVERSION, not processing: no gain, no
// filtering, no normalisation (frozen front-end rule). Samples beyond ±1.0
// are clamped, and every sample that lands on the rails (|Int16| ≥ 32 766) is
// counted so clipping is visible in metadata. Until 2026-10-14 only samples
// BEYOND ±1.0 were counted; a converter that saturates AT full scale (USB-C
// EarPods, P03) went unseen. Bundles from before that date under-report.
import Foundation

public final class WAVWriter {
    public let url: URL
    public let sampleRate: Int
    public let channels: Int
    public private(set) var framesWritten: Int = 0
    public private(set) var isClosed = false
    private let handle: FileHandle

    public init(url: URL, sampleRate: Int, channels: Int = 1) throws {
        self.url = url
        self.sampleRate = sampleRate
        self.channels = channels
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Self.header(sampleRate: sampleRate, channels: channels, dataBytes: 0))
    }

    public func append(_ samples: [Int16]) throws {
        precondition(!isClosed, "append after close")
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            let v = UInt16(bitPattern: s)
            data.append(UInt8(v & 0xff))
            data.append(UInt8(v >> 8))
        }
        try handle.write(contentsOf: data)
        framesWritten += samples.count / channels
    }

    public func close() throws {
        guard !isClosed else { return }
        isClosed = true
        let dataBytes = framesWritten * channels * 2
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.header(sampleRate: sampleRate, channels: channels, dataBytes: dataBytes))
        try handle.close()
    }

    public static func header(sampleRate: Int, channels: Int, dataBytes: Int) -> Data {
        var d = Data(capacity: 44)
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        func tag(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
        tag("RIFF"); u32(36 + dataBytes)
        tag("WAVE")
        tag("fmt "); u32(16); u16(1); u16(channels); u32(sampleRate)
        u32(sampleRate * channels * 2); u16(channels * 2); u16(16)
        tag("data"); u32(dataBytes)
        return d
    }
}

public enum Int16Conversion {
    public static func clamp(_ x: Float) -> Int16 {
        let scaled = (x * 32767).rounded()
        return Int16(max(-32768, min(32767, scaled)))
    }

    /// A converted sample at or beyond this magnitude is on the rails: −32 768…−32 766 or 32 766…32 767.
    /// Same threshold as `eval/check_capture.py` `audio_rails`.
    public static let railMagnitude = 32766

    /// Converts a Float32 buffer to Int16 and counts samples on the rails (|Int16| ≥ `railMagnitude`).
    public static func convert(_ floats: UnsafeBufferPointer<Float>) -> (samples: [Int16], clipped: Int) {
        var out = [Int16](repeating: 0, count: floats.count)
        var clipped = 0
        for i in 0..<floats.count {
            let v = clamp(floats[i])
            if abs(Int(v)) >= railMagnitude { clipped += 1 }
            out[i] = v
        }
        return (out, clipped)
    }
}
