// Is the strap giving us what the labels need? Judged by RR intervals arriving at a plausible heart
// rate — NOT by the H10's "sensor contact" flag, which this strap reports inconsistently (E0922-1:
// contact false on every packet while RR arrived on 100 % of them). The flag is kept for display.
import Foundation

public struct StrapSignal: Equatable {
    public enum Status: Equatable { case good, noRR, noData }
    public static let windowS = 5.0
    public static let minRRPackets = 3
    public static let plausibleHR = 30...220

    private struct Sample: Equatable { let t: UInt64; let hr: Int; let hasRR: Bool }
    private var samples: [Sample] = []
    public private(set) var lastContactFlag: Bool?

    public init() {}

    public mutating func add(tNs: UInt64, hr: Int, hasRR: Bool, contactFlag: Bool) {
        samples.append(Sample(t: tNs, hr: hr, hasRR: hasRR))
        lastContactFlag = contactFlag
        let keep = UInt64(2 * Self.windowS * 1e9)
        if tNs > keep { samples.removeAll { $0.t < tNs - keep } }
    }

    public mutating func reset() { samples.removeAll(); lastContactFlag = nil }

    public func status(now: UInt64) -> Status {
        let w = UInt64(Self.windowS * 1e9)
        let recent = samples.filter { $0.t <= now && now - $0.t <= w }
        if recent.isEmpty { return .noData }
        let good = recent.filter { $0.hasRR && Self.plausibleHR.contains($0.hr) }.count
        return good >= Self.minRRPackets ? .good : .noRR
    }

    public func isGood(now: UInt64) -> Bool { status(now: now) == .good }
}
