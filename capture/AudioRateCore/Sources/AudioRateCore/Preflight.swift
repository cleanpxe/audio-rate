// Pre-flight gate before Record, and the live heard/felt check after a Knock or Clap mark.
import Foundation

public struct PreflightInputs: Equatable {
    public var participantCode: String
    public var readbacksOk: Bool
    public var strapReady: Bool
    /// RR intervals arriving at a plausible HR (StrapSignal), not the H10's contact flag.
    public var strapSignal: Bool
    public var batteryPercent: Int?
    public var freeBytes: Int64?
    public var otherBluetoothOff: Bool
    public var referenceReady: Bool
    public init(participantCode: String, readbacksOk: Bool, strapReady: Bool, strapSignal: Bool, batteryPercent: Int?,
                freeBytes: Int64?, otherBluetoothOff: Bool, referenceReady: Bool) {
        self.participantCode = participantCode; self.readbacksOk = readbacksOk; self.strapReady = strapReady
        self.strapSignal = strapSignal; self.batteryPercent = batteryPercent; self.freeBytes = freeBytes
        self.otherBluetoothOff = otherBluetoothOff; self.referenceReady = referenceReady
    }
}

public struct PreflightItem: Codable, Equatable {
    public enum State: String, Codable { case pass, warn, fail }
    public var id: String
    public var title: String
    public var state: State
    public var detail: String
}

public enum Preflight {
    public static let minBatteryPercent = 30
    public static let minFreeBytes: Int64 = 1_000_000_000

    public static func evaluate(_ i: PreflightInputs) -> [PreflightItem] {
        let participant = i.participantCode.hasPrefix("P")
        var out: [PreflightItem] = []
        out.append(.init(id: "readbacks", title: "Capture readbacks", state: i.readbacksOk ? .pass : .fail,
                         detail: i.readbacksOk ? "unprocessed path confirmed" : "a readback failed — see Blocked"))
        let strap: PreflightItem.State
        let strapDetail: String
        if !i.strapReady { strap = participant ? .fail : .warn; strapDetail = participant ? "required for participant sessions" : "no strap (allowed for TEST)" }
        else if !i.strapSignal { strap = participant ? .fail : .warn; strapDetail = "no RR intervals — wet the electrodes, fit the strap snugly" }
        else { strap = .pass; strapDetail = "ready, RR arriving" }
        out.append(.init(id: "strap", title: "Polar H10", state: strap, detail: strapDetail))
        if let b = i.batteryPercent { out.append(.init(id: "battery", title: "Phone battery", state: b >= minBatteryPercent ? .pass : .fail, detail: "\(b) % (min \(minBatteryPercent) %)")) }
        else { out.append(.init(id: "battery", title: "Phone battery", state: .warn, detail: "unknown")) }
        if let f = i.freeBytes { out.append(.init(id: "storage", title: "Free storage", state: f >= minFreeBytes ? .pass : .fail, detail: String(format: "%.1f GB (min 1 GB)", Double(f) / 1e9))) }
        else { out.append(.init(id: "storage", title: "Free storage", state: .warn, detail: "unknown")) }
        out.append(.init(id: "bluetooth", title: "Other Bluetooth clients off", state: i.otherBluetoothOff ? .pass : .fail, detail: "ThinkPad, trainer app on another device"))
        out.append(.init(id: "reference", title: "reference.wav ready on the external speaker", state: i.referenceReady ? .pass : .fail, detail: "not the MacBook speakers · taped distance · volume set"))
        return out
    }

    public static func canRecord(_ items: [PreflightItem]) -> Bool { !items.contains { $0.state == .fail } }
}

public enum ImpulseCheck {
    public struct Result: Equatable {
        public let heardDbfs: Double?
        public let feltJerkG: Double?
        public let heard: Bool
        public let felt: Bool?
    }
    public static let audibleDbfs = -40.0   // same threshold as eval/check_clap.py

    /// audioPeaks: (host ns, |peak| full scale 0…1) per buffer; accMags: (host ns, |a| in g).
    public static func evaluate(markNs: UInt64, audioPeaks: [(UInt64, Float)], accMags: [(UInt64, Double)],
                                windowS: Double = 1.5, needFelt: Bool) -> Result {
        let w = UInt64(windowS * 1e9)
        let lo = markNs > w ? markNs - w : 0, hi = markNs + w
        let peak = audioPeaks.filter { $0.0 >= lo && $0.0 <= hi }.map { Double($0.1) }.max()
        let dbfs = peak.flatMap { $0 > 0 ? 20 * log10($0) : nil }
        let heard = (dbfs ?? -200) >= audibleDbfs
        guard needFelt, accMags.count > 2 else { return Result(heardDbfs: dbfs, feltJerkG: nil, heard: heard, felt: nil) }
        var jerks: [(UInt64, Double)] = []
        for i in 1..<accMags.count { jerks.append((accMags[i].0, abs(accMags[i].1 - accMags[i - 1].1))) }
        let median = jerks.map(\.1).sorted()[jerks.count / 2]
        let inWin = jerks.filter { $0.0 >= lo && $0.0 <= hi }.map(\.1).max()
        let felt = (inWin ?? 0) >= max(5 * median, 0.01)
        return Result(heardDbfs: dbfs, feltJerkG: inWin, heard: heard, felt: felt)
    }
}
