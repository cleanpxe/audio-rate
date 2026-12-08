// Display-only feed for the live graphs. Receives COPIES of the audio tap buffers and ECG packets,
// keeps the last 20 s on its own low-priority queue, and renders a snapshot on request.
// Nothing here writes to the bundle; if it falls behind, the recording is unaffected.
import CoreGraphics
import Foundation
import AudioRateCore

struct LiveSnapshot {
    let spectrogram: CGImage?
    let maxHz: Double
    let ecgPoints: [CGPoint]          // x, y normalised to 0…1 (x = 1 is the newest sample)
    let ecgRangeUv: (lo: Float, hi: Float)?
}

final class LiveFeed {
    static let windowSeconds = 20.0
    private let queue = DispatchQueue(label: "com.cleanpxe.audiorate.live", qos: .utility)
    private var spectro: SpectrogramBuilder?
    private var ecg = TimedSeries(windowSeconds: LiveFeed.windowSeconds)
    private var peaks = TimedSeries(windowSeconds: LiveFeed.windowSeconds)    // per tap buffer: (arrival host ns, |peak|)
    private var accMags = TimedSeries(windowSeconds: LiveFeed.windowSeconds)  // (CMLogItem ns, |a| g)
    private static let palette: [(UInt8, UInt8, UInt8)] = LiveFeed.makePalette()

    func reset(sampleRate: Double) {
        queue.async {
            self.spectro = SpectrogramBuilder(sampleRate: sampleRate, historySeconds: LiveFeed.windowSeconds)
            self.ecg.reset(); self.peaks.reset(); self.accMags.reset()
        }
    }

    func audio(_ samples: [Float]) {
        let t = HostClock.nowNanoseconds()
        var peak: Float = 0
        for v in samples { peak = max(peak, abs(v)) }
        queue.async { self.spectro?.append(samples); self.peaks.append(timeNs: t, value: peak) }
    }

    func acc(tNs: UInt64, g: Double) { queue.async { self.accMags.append(timeNs: tNs, value: Float(g)) } }

    /// Heard/felt check for a mark, evaluated 1.6 s after it so the window is filled; result on main.
    func impulse(markNs: UInt64, needFelt: Bool, _ done: @escaping (ImpulseCheck.Result) -> Void) {
        queue.asyncAfter(deadline: .now() + 1.6) {
            let p = self.peaks.snapshot(), a = self.accMags.snapshot()
            let r = ImpulseCheck.evaluate(markNs: markNs,
                                          audioPeaks: Array(zip(p.times, p.values)),
                                          accMags: zip(a.times, a.values).map { ($0, Double($1)) },
                                          needFelt: needFelt)
            DispatchQueue.main.async { done(r) }
        }
    }

    func ecg(times: [UInt64], uv: [Int32]) {
        queue.async { for (t, v) in zip(times, uv) { self.ecg.append(timeNs: t, value: Float(v)) } }
    }

    /// Builds a snapshot on the feed queue and delivers it on the main queue.
    func snapshot(_ done: @escaping (LiveSnapshot) -> Void) {
        queue.async {
            let snap = self.makeSnapshot()
            DispatchQueue.main.async { done(snap) }
        }
    }

    private func makeSnapshot() -> LiveSnapshot {
        var image: CGImage?
        var maxHz = 4000.0
        if let s = spectro {
            maxHz = s.rowFrequency(s.rows - 1)
            image = Self.render(columns: s.snapshot(), rows: s.rows, capacity: s.columnsCapacity, floor: s.floorDb, ceil: s.ceilDb)
        }
        let (times, values) = ecg.snapshot()
        guard let tEnd = times.last, values.count > 1 else { return LiveSnapshot(spectrogram: image, maxHz: maxHz, ecgPoints: [], ecgRangeUv: nil) }
        let sorted = values.sorted()
        let lo = sorted[Int(Double(sorted.count - 1) * 0.01)], hi = sorted[Int(Double(sorted.count - 1) * 0.99)]
        let span = max(hi - lo, 50)                         // at least 50 µV so a flat line stays flat
        let window = LiveFeed.windowSeconds * 1e9
        let points = zip(times, values).map { t, v in
            CGPoint(x: 1 - Double(tEnd - t) / window, y: Double(min(max((v - lo) / span, -0.1), 1.1)))
        }
        return LiveSnapshot(spectrogram: image, maxHz: maxHz, ecgPoints: points, ecgRangeUv: (lo, hi))
    }

    /// Columns oldest → newest become x left → right (padded on the left until 20 s exist); 0 Hz at the bottom.
    private static func render(columns: [[Float]], rows: Int, capacity: Int, floor: Float, ceil: Float) -> CGImage? {
        let width = capacity, height = rows
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let pad = width - columns.count
        for x in 0..<width {
            let col = x >= pad ? columns[x - pad] : nil
            for r in 0..<rows {
                let db = col?[r] ?? floor
                let idx = Int(((db - floor) / (ceil - floor) * 255).rounded())
                let (cr, cg, cb) = palette[max(0, min(255, idx))]
                let o = ((height - 1 - r) * width + x) * 4
                bytes[o] = cr; bytes[o + 1] = cg; bytes[o + 2] = cb; bytes[o + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Dark → purple → red → orange → pale yellow (perceptually ordered, readable on a phone).
    private static func makePalette() -> [(UInt8, UInt8, UInt8)] {
        let stops: [(Double, Double, Double, Double)] = [(0, 0, 0, 4), (0.25, 50, 12, 95), (0.5, 180, 40, 90), (0.75, 245, 125, 30), (1, 252, 250, 190)]
        return (0..<256).map { i in
            let t = Double(i) / 255
            let k = max(0, min(stops.count - 2, stops.lastIndex { $0.0 <= t } ?? 0))
            let (t0, r0, g0, b0) = stops[k], (t1, r1, g1, b1) = stops[k + 1]
            let f = (t - t0) / (t1 - t0)
            return (UInt8(r0 + (r1 - r0) * f), UInt8(g0 + (g1 - g0) * f), UInt8(b0 + (b1 - b0) * f))
        }
    }
}

@MainActor
final class LiveGraphsModel: ObservableObject {
    @Published var spectrogram: CGImage?
    @Published var maxHz: Double = 4000
    @Published var ecgPoints: [CGPoint] = []
    @Published var ecgRangeUv: (lo: Float, hi: Float)?
    private var timer: Timer?

    /// Redraws ten times a second while recording.
    func start(feed: LiveFeed) {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            feed.snapshot { snap in
                Task { @MainActor [weak self] in self?.apply(snap) }
            }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func apply(_ s: LiveSnapshot) {
        spectrogram = s.spectrogram
        maxHz = s.maxHz
        ecgPoints = s.ecgPoints
        ecgRangeUv = s.ecgRangeUv
    }
}
