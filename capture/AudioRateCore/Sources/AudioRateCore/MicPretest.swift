// The Mic pretest's arithmetic (Home › Mic pretest, 2026-10-14). Pure, so it is unit-tested here; the app's
// MicPretest engine only feeds it buffers. Nothing in the pretest is written to disk: these numbers are the
// whole output (repo CLAUDE.md non-negotiable 1 — no recording leaves the session bundle).
import Foundation

/// Running statistics over one stretch of input: peak, samples on the rails, and the level of 100 ms frames.
public struct PretestStats: Equatable {
    public let sampleRate: Double
    public private(set) var samples = 0
    public private(set) var railSamples = 0
    private var peak: Float = 0
    private var frameDbfs: [Double] = []
    private var frameSumSq: Double = 0
    private var frameCount = 0
    private let frameLength: Int

    public init(sampleRate: Double, frameSeconds: Double = 0.1) {
        self.sampleRate = sampleRate
        frameLength = max(1, Int(sampleRate * frameSeconds))
    }

    public mutating func add(_ buffer: UnsafeBufferPointer<Float>) {
        for x in buffer {
            samples += 1
            if abs(Int(Int16Conversion.clamp(x))) >= Int16Conversion.railMagnitude { railSamples += 1 }
            peak = max(peak, abs(x))
            frameSumSq += Double(x) * Double(x); frameCount += 1
            if frameCount == frameLength {
                let rms = (frameSumSq / Double(frameLength)).squareRoot()
                frameDbfs.append(rms > 0 ? 20 * log10(rms) : -120)
                frameSumSq = 0; frameCount = 0
            }
        }
    }

    public mutating func add(_ samples: [Float]) { samples.withUnsafeBufferPointer { add($0) } }

    public var peakDbfs: Double { peak > 0 ? 20 * log10(Double(peak)) : -120 }
    /// 5th percentile of frame levels: what the mic hears between breaths.
    public var floorDbfs: Double { percentile(0.05) }
    /// 95th percentile of frame levels: the breath peaks.
    public var breathDbfs: Double { percentile(0.95) }

    private func percentile(_ p: Double) -> Double {
        guard !frameDbfs.isEmpty else { return -120 }
        let s = frameDbfs.sorted()
        return s[Int(p * Double(s.count - 1))]
    }
}

/// One gain of the sweep, summarised.
public struct PretestStep: Equatable {
    public let gain: Double, seconds: Double, railSamples: Int, samples: Int
    public let peakDbfs: Double, breathDbfs: Double, floorDbfs: Double
    public var railPercent: Double { samples > 0 ? 100 * Double(railSamples) / Double(samples) : 0 }

    public init(gain: Double, seconds: Double, railSamples: Int, samples: Int, peakDbfs: Double, breathDbfs: Double, floorDbfs: Double) {
        self.gain = gain; self.seconds = seconds; self.railSamples = railSamples; self.samples = samples
        self.peakDbfs = peakDbfs; self.breathDbfs = breathDbfs; self.floorDbfs = floorDbfs
    }

    public init(gain: Double, stats s: PretestStats) {
        self.init(gain: gain, seconds: Double(s.samples) / s.sampleRate, railSamples: s.railSamples, samples: s.samples,
                  peakDbfs: s.peakDbfs, breathDbfs: s.breathDbfs, floorDbfs: s.floorDbfs)
    }
}

public enum PretestAdvice {
    public static let sweepGains: [Double] = [0.75, 0.5, 0.35, 0.25]
    public static let stepSeconds: Double = 15
    /// A recommended gain must leave this much headroom: peak at or below −3 dBFS, and no sample on the rails.
    public static let headroomDbfs: Double = -3
    /// If the breath level moves less than this across the whole sweep, the gain is not doing anything.
    public static let minimumLevelSpanDb: Double = 1.5

    public enum Reason: String, Equatable {
        case gainAfterConverter = "rails at every gain while the level drops: the gain acts after the converter, so lowering it cannot stop clipping — move the mic or change it"
        case gainHasNoEffect = "the level does not follow the gain: this route ignores the setting"
        case noUsableGain = "no gain in the sweep is free of the rails with 3 dB of headroom — breathe as hard as in stage 4 and try lower gains, or move the mic"
    }

    public enum Recommendation: Equatable { case gain(Double), none(Reason) }

    public static func recommend(_ steps: [PretestStep]) -> Recommendation {
        let byGain = steps.sorted { $0.gain > $1.gain }
        if let hi = byGain.first, let lo = byGain.last, byGain.count >= 2,
           abs(hi.breathDbfs - lo.breathDbfs) < minimumLevelSpanDb {
            return .none(.gainHasNoEffect)
        }
        if let best = byGain.first(where: { $0.railSamples == 0 && $0.peakDbfs <= headroomDbfs }) {
            return .gain(best.gain)
        }
        if !byGain.isEmpty && byGain.allSatisfy({ $0.railSamples > 0 }) { return .none(.gainAfterConverter) }
        return .none(.noUsableGain)
    }

    /// Plain text for the vault: no audio, no identity, the numbers only.
    public static func summary(mic: String, portType: String, device: String, steps: [PretestStep],
                               recommendation: Recommendation, date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        var lines = ["Mic pretest \(f.string(from: date))", "mic: \(mic) (\(portType)) on \(device)",
                     "gain   peak dBFS   breath dBFS   floor dBFS   rails"]
        for s in steps.sorted(by: { $0.gain > $1.gain }) {
            lines.append(String(format: "%.2f   %8.1f   %11.1f   %10.1f   %d (%.3f %%)",
                                s.gain, s.peakDbfs, s.breathDbfs, s.floorDbfs, s.railSamples, s.railPercent))
        }
        switch recommendation {
        case .gain(let g): lines.append(String(format: "recommended pinned gain: %.2f (highest gain with no rails and peak ≤ %.0f dBFS)", g, headroomDbfs))
        case .none(let r): lines.append("no recommendation: \(r.rawValue)")
        }
        return lines.joined(separator: "\n")
    }
}
