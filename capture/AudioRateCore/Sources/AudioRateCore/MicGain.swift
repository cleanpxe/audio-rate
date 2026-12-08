// One pinned input gain per microphone model (decided 2026-10-14, option 2). Level is signal, so each
// settable mic records at one fixed, verified, logged gain; a single value for every mic left the worn
// USB-C EarPods clipping from the warm-up on at 0.75 (P03: 1 018 488 samples on the rails) while the
// Kraken boom peaked near −12 dBFS. Cross-device level differences are handled by calibration-tone
// normalisation downstream. Values come from the Mic pretest gain sweep (Home › Mic pretest).
//
// Matching: case-insensitive substring of AVAudioSessionPortDescription.portName, first entry wins.
// eval/check_capture.py mirrors this table; its test reads THIS FILE, so keep one entry per line in the
// form  .init(match: "Name", gain: 0.00),
import Foundation

public enum MicGain {
    public struct Entry: Equatable { public let match: String; public let gain: Double
        public init(match: String, gain: Double) { self.match = match; self.gain = gain } }

    /// Any settable mic not in the table.
    public static let defaultGain: Double = 0.75

    public static let table: [Entry] = [
        .init(match: "EarPods", gain: 0.75),          // provisional until the pretest sweep (P03 clipped at 0.75)
        .init(match: "Razer Kraken", gain: 0.75),     // E1007-1: peaks ≈ −12 dBFS at 0.75, no clipping
    ]

    public static func studyGain(forPortName name: String, table: [Entry] = MicGain.table) -> Double {
        let n = name.lowercased()
        return table.first { n.contains($0.match.lowercased()) }?.gain ?? defaultGain
    }
}
