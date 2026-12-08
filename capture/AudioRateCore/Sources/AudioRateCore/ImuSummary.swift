// IMU bookkeeping kept pure so it is unit-tested on the Mac; MotionLogger only
// feeds timestamps in. Timestamps are ns on the mach axis (CMLogItem.timestamp × 1e9).
import Foundation

public struct ImuSensorStats: Codable, Equatable {
    public var count: Int
    public var achievedHz: Double
    public var dropouts: Int
    public var maxGapMs: Double
    public var firstTNs: UInt64?
    public var lastTNs: UInt64?

    public init(count: Int, achievedHz: Double, dropouts: Int, maxGapMs: Double, firstTNs: UInt64?, lastTNs: UInt64?) {
        self.count = count; self.achievedHz = achievedHz; self.dropouts = dropouts
        self.maxGapMs = maxGapMs; self.firstTNs = firstTNs; self.lastTNs = lastTNs
    }
}

public struct ImuStatsAccumulator {
    public private(set) var count = 0
    public private(set) var firstTNs: UInt64?
    public private(set) var lastTNs: UInt64?
    public private(set) var dropouts = 0
    public private(set) var maxGapNs: UInt64 = 0

    public init() {}

    /// A gap larger than 1.5 × the expected interval is one dropout.
    public mutating func add(tNs: UInt64, expectedIntervalNs: UInt64) {
        if let last = lastTNs, tNs > last {
            let gap = tNs - last
            if gap > expectedIntervalNs + expectedIntervalNs / 2 { dropouts += 1 }
            if gap > maxGapNs { maxGapNs = gap }
        }
        if firstTNs == nil { firstTNs = tNs }
        lastTNs = tNs
        count += 1
    }

    public func stats() -> ImuSensorStats {
        var hz = 0.0
        if let f = firstTNs, let l = lastTNs, count > 1, l > f {
            hz = Double(count - 1) / (Double(l - f) / 1e9)
        }
        return ImuSensorStats(count: count, achievedHz: hz, dropouts: dropouts,
                              maxGapMs: Double(maxGapNs) / 1e6, firstTNs: firstTNs, lastTNs: lastTNs)
    }
}

public struct ImuSummary: Codable, Equatable {
    public var file: String
    public var requestedHz: Double
    public var acc: ImuSensorStats
    public var gyr: ImuSensorStats
    public var startHostNs: UInt64
    /// first accelerometer timestamp − start host time, ms. Small positive = same clock axis.
    public var clockDeltaMs: Double?
    public var errors: Int

    public init(file: String, requestedHz: Double, acc: ImuSensorStats, gyr: ImuSensorStats,
                startHostNs: UInt64, clockDeltaMs: Double?, errors: Int) {
        self.file = file; self.requestedHz = requestedHz; self.acc = acc; self.gyr = gyr
        self.startHostNs = startHostNs; self.clockDeltaMs = clockDeltaMs; self.errors = errors
    }
}

public struct MotionReadbacks: Codable, Equatable {
    public var accelerometerAvailable: Bool
    public var gyroAvailable: Bool
    public var requestedHz: Double
    public init(accelerometerAvailable: Bool, gyroAvailable: Bool, requestedHz: Double) {
        self.accelerometerAvailable = accelerometerAvailable
        self.gyroAvailable = gyroAvailable
        self.requestedHz = requestedHz
    }
}
