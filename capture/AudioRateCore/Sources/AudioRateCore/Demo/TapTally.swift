import Foundation

/// One 15 s pulse count tapped on the screen: one tap per heartbeat. Times are seconds since the round started. The
/// view keeps the round's clock; this type only decides which taps count.
public struct TapTally {
    /// Taps closer than this to the last accepted tap are one double touch (0.2 s is 300 beats a minute).
    public static let minGapS = 0.2

    public private(set) var count = 0
    private var lastS: Double?

    public init() {}

    /// Counts a tap at `t` seconds into the round and returns true; returns false (and counts nothing) for a tap
    /// outside the round (below 0, at or after 15 s, NaN) or within `minGapS` of the last accepted tap.
    @discardableResult
    public mutating func tap(atS t: Double) -> Bool {
        guard t >= 0, t < DemoFlow.countIntervalS else { return false }
        // 1 µs of slack, so taps exactly 0.2 s apart count despite rounding (1.2 - 1.0 is 0.19999… in Double).
        if let last = lastS, t - last < Self.minGapS - 1e-6 { return false }
        lastS = t
        count += 1
        return true
    }

    /// The number the +/- entry starts at: the tally when it lies in `range`, else `fallback` (no taps, or a person who
    /// counted in their head).
    public func preset(in range: ClosedRange<Int>, fallback: Int) -> Int {
        range.contains(count) ? count : fallback
    }
}

/// One running count round on a monotonic clock (seconds of system uptime, the time base of `UITouch.timestamp` and
/// `ProcessInfo.systemUptime`). The tally and the 15 s countdown share one start instant, the moment the tap button is
/// on screen, and each tap is timed by its own touch time, so a tap handed over late (a busy main thread delivers
/// queued touches together) still counts as the beat it was. `speed` > 1 runs the round faster (DEBUG `-demoSpeed`).
public struct TapRound {
    public let startS: Double
    public let speed: Double
    public private(set) var tally = TapTally()

    public init(startS: Double, speed: Double = 1) {
        self.startS = startS
        self.speed = speed
    }

    /// Seconds into the round at uptime `t`, on the round's (speed-scaled) clock.
    public func elapsedS(atUptime t: Double) -> Double { (t - startS) * speed }

    public func remainingS(atUptime t: Double) -> Double { max(0, DemoFlow.countIntervalS - elapsedS(atUptime: t)) }

    public func isOver(atUptime t: Double) -> Bool { elapsedS(atUptime: t) >= DemoFlow.countIntervalS }

    /// Counts a touch that happened at uptime `t` (TapTally's rules: inside the round, not a double touch).
    @discardableResult
    public mutating func tap(atUptime t: Double) -> Bool { tally.tap(atS: elapsedS(atUptime: t)) }
}
