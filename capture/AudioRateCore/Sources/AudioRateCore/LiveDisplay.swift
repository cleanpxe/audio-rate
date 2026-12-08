// Display-only helpers for the live graphs. They read COPIES of the audio and ECG; nothing here
// is on the capture path, and nothing here is a feature for the model (that is `features/`).
import Accelerate
import Foundation

/// Rolling spectrogram: Hann-windowed FFT columns at a fixed rate, 0…maxHz, in dBFS (RMS of the
/// component), clamped to [floorDb, ceilDb]. Not thread-safe: drive it from one queue.
public final class SpectrogramBuilder {
    public let sampleRate: Double
    public let fftSize: Int
    public let hop: Int
    public let rows: Int
    public let columnsCapacity: Int
    public let floorDb: Float
    public let ceilDb: Float

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private let windowSum: Float
    private var frame: [Float]            // the last fftSize samples
    private var pending: [Float] = []     // samples since the last column
    private var columns: [[Float]] = []
    private var head = 0                  // ring start when full

    public init(sampleRate: Double, fftSize: Int = 2048, columnsPerSecond: Double = 10, maxHz: Double = 4000,
                historySeconds: Double = 20, floorDb: Float = -100, ceilDb: Float = -20) {
        precondition(fftSize > 0 && fftSize & (fftSize - 1) == 0, "fftSize must be a power of two")
        self.sampleRate = sampleRate
        self.fftSize = fftSize
        self.hop = max(1, Int((sampleRate / columnsPerSecond).rounded()))
        self.rows = min(fftSize / 2, Int(maxHz / (sampleRate / Double(fftSize)))) + 1
        self.columnsCapacity = Int((historySeconds * columnsPerSecond).rounded())
        self.floorDb = floorDb
        self.ceilDb = ceilDb
        log2n = vDSP_Length(log2(Double(fftSize)).rounded())
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = (0..<fftSize).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(fftSize))) }
        windowSum = window.reduce(0, +)
        frame = [Float](repeating: 0, count: fftSize)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    public func rowFrequency(_ row: Int) -> Double { Double(row) * sampleRate / Double(fftSize) }

    public func reset() {
        frame = [Float](repeating: 0, count: fftSize); pending.removeAll(); columns.removeAll(); head = 0
    }

    public func append(_ samples: [Float]) {
        pending.append(contentsOf: samples)
        var consumed = 0
        while pending.count - consumed >= hop {
            let chunk = pending[consumed..<(consumed + hop)]
            if hop >= fftSize { frame = Array(chunk.suffix(fftSize)) }
            else { frame.removeFirst(hop); frame.append(contentsOf: chunk) }
            push(column())
            consumed += hop
        }
        if consumed > 0 { pending.removeFirst(consumed) }
    }

    /// Oldest → newest, at most `columnsCapacity` columns of `rows` values.
    public func snapshot() -> [[Float]] {
        columns.count < columnsCapacity ? columns : Array(columns[head...] + columns[..<head])
    }

    private func push(_ c: [Float]) {
        if columns.count < columnsCapacity { columns.append(c) }
        else { columns[head] = c; head = (head + 1) % columnsCapacity }
    }

    private func column() -> [Float] {
        let half = fftSize / 2
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(frame, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var out = [Float](repeating: floorDb, count: rows)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // vDSP's real FFT returns 2×X; the true sinusoid peak is 2|X|/Σw = |X_vdsp|/Σw.
                for k in 0..<rows {
                    let rms: Float
                    if k == 0 {
                        rms = abs(split.realp[0]) / (2 * windowSum)
                    } else if k == half {
                        // vDSP packs the Nyquist component in imagp[0].
                        rms = abs(split.imagp[0]) / (2 * windowSum)
                    } else {
                        rms = hypot(split.realp[k], split.imagp[k]) / windowSum / Float(2).squareRoot()
                    }
                    let db = 20 * log10(max(rms, 1e-12))
                    out[k] = min(ceilDb, max(floorDb, db))
                }
            }
        }
        return out
    }
}

/// Values stamped with a monotonic ns time, keeping only the last `windowSeconds`.
public struct TimedSeries {
    public let windowNs: UInt64
    private var times: [UInt64] = []
    private var values: [Float] = []
    private var start = 0

    public init(windowSeconds: Double) { windowNs = UInt64(windowSeconds * 1e9) }

    public mutating func append(timeNs: UInt64, value: Float) {
        if let last = times.last, timeNs <= last { return }     // out of order: drop, the display must stay monotonic
        times.append(timeNs); values.append(value)
        let cutoff = timeNs > windowNs ? timeNs - windowNs : 0
        while start < times.count && times[start] < cutoff { start += 1 }
        if start > 4096 && start > times.count / 2 {
            times.removeFirst(start); values.removeFirst(start); start = 0
        }
    }

    public func snapshot() -> (times: [UInt64], values: [Float]) { (Array(times[start...]), Array(values[start...])) }

    public mutating func reset() { times.removeAll(); values.removeAll(); start = 0 }
}
