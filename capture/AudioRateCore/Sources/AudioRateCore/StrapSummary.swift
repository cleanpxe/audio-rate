// Strap bookkeeping kept pure and Mac-tested. Polar timestamps are ns since
// 2000-01-01T00:00:00Z (documentation/TimeSystemExplained.md); phone arrival
// times are HostClock ns. Both are logged; the QA script measures their drift.
import Foundation

public enum PolarTime {
    /// 1970-01-01 → 2000-01-01 in ns (TimeSystemExplained.md, Note 1).
    public static let epochOffsetNs: UInt64 = 946_684_800_000_000_000
    public static func unixNs(fromPolarNs p: UInt64) -> UInt64 { p &+ epochOffsetNs }
    public static func polarNs(fromUnixNs u: UInt64) -> UInt64 { u &- epochOffsetNs }
}

public struct StreamSettingsRecord: Codable, Equatable {
    public var offered: [String: [UInt32]]
    public var chosen: [String: UInt32]
    public init(offered: [String: [UInt32]], chosen: [String: UInt32]) { self.offered = offered; self.chosen = chosen }

    /// Every offered key at its maximum (the SDK's maxSettings()).
    public static func chooseMax(offered: [String: [UInt32]]) -> [String: UInt32] {
        offered.compactMapValues { $0.max() }
    }

    /// ACC: 100 Hz, 4 G, 16-bit when offered; every other key (and any absent preference) at its max.
    public static func chooseAcc(offered: [String: [UInt32]]) -> [String: UInt32] {
        var chosen = chooseMax(offered: offered)
        let preferred: [String: UInt32] = ["sample_rate": 100, "range": 4, "resolution": 16]
        for (key, want) in preferred where offered[key]?.contains(want) == true { chosen[key] = want }
        return chosen
    }
}

public struct StrapStreamStats: Codable, Equatable {
    public var packets: Int
    public var samples: Int
    public var firstPolarTsNs: UInt64?
    public var lastPolarTsNs: UInt64?
    public var maxGapMs: Double
    public var firstArrivalMinusPolarMs: Double?
    public var endedEarly: Bool
    public var lastError: String?
    public init(packets: Int, samples: Int, firstPolarTsNs: UInt64?, lastPolarTsNs: UInt64?, maxGapMs: Double,
                firstArrivalMinusPolarMs: Double?, endedEarly: Bool, lastError: String?) {
        self.packets = packets; self.samples = samples; self.firstPolarTsNs = firstPolarTsNs; self.lastPolarTsNs = lastPolarTsNs
        self.maxGapMs = maxGapMs; self.firstArrivalMinusPolarMs = firstArrivalMinusPolarMs; self.endedEarly = endedEarly; self.lastError = lastError
    }
}

public struct StrapStreamAccumulator {
    public private(set) var packets = 0
    public private(set) var samples = 0
    public private(set) var firstPolarTsNs: UInt64?
    public private(set) var lastPolarTsNs: UInt64?
    public private(set) var maxGapNs: UInt64 = 0
    public private(set) var firstArrivalMinusPolarMs: Double?
    public var endedEarly = false
    public var lastError: String?
    public init() {}

    public mutating func add(packetArrivalNs: UInt64, sampleTsNs: [UInt64]) {
        packets += 1
        for ts in sampleTsNs {
            if let last = lastPolarTsNs, ts > last, ts - last > maxGapNs { maxGapNs = ts - last }
            if firstPolarTsNs == nil {
                firstPolarTsNs = ts
                firstArrivalMinusPolarMs = Double(Int64(bitPattern: packetArrivalNs &- ts)) / 1e6
            }
            lastPolarTsNs = ts
            samples += 1
        }
    }

    public func stats() -> StrapStreamStats {
        StrapStreamStats(packets: packets, samples: samples, firstPolarTsNs: firstPolarTsNs, lastPolarTsNs: lastPolarTsNs,
                         maxGapMs: Double(maxGapNs) / 1e6, firstArrivalMinusPolarMs: firstArrivalMinusPolarMs,
                         endedEarly: endedEarly, lastError: lastError)
    }
}

public struct StrapRRStats: Codable, Equatable {
    public var packets: Int
    public var packetsWithRr: Int
    public var rrCount: Int
    public var contactTruePackets: Int
    public init(packets: Int, packetsWithRr: Int, rrCount: Int, contactTruePackets: Int) {
        self.packets = packets; self.packetsWithRr = packetsWithRr; self.rrCount = rrCount; self.contactTruePackets = contactTruePackets
    }
}

public struct StrapRRAccumulator {
    public private(set) var packets = 0, packetsWithRr = 0, rrCount = 0, contactTruePackets = 0
    public init() {}
    public mutating func add(rrsMs: [Int], contact: Bool) {
        packets += 1
        if !rrsMs.isEmpty { packetsWithRr += 1; rrCount += rrsMs.count }
        if contact { contactTruePackets += 1 }
    }
    public func stats() -> StrapRRStats {
        StrapRRStats(packets: packets, packetsWithRr: packetsWithRr, rrCount: rrCount, contactTruePackets: contactTruePackets)
    }
}

public struct StrapSummary: Codable, Equatable {
    public var deviceId: String
    public var name: String?
    public var batteryPercent: Int?
    public var deviceInfo: [String: String]
    public var localTimeSetUnixNs: UInt64?
    public var localTimeReadbackUnixNs: UInt64?
    public var ecg: StreamSettingsRecord?
    public var acc: StreamSettingsRecord?
    public var rr: StrapRRStats
    public var ecgStats: StrapStreamStats
    public var accStats: StrapStreamStats
    public var disconnects: Int
    public var files: [String]
    /// Non-fatal setup problems (e.g. clock set/readback), reported not hidden.
    public var setupWarnings: [String]
    public init(deviceId: String, name: String?, batteryPercent: Int?, deviceInfo: [String: String],
                localTimeSetUnixNs: UInt64?, localTimeReadbackUnixNs: UInt64?,
                ecg: StreamSettingsRecord?, acc: StreamSettingsRecord?, rr: StrapRRStats,
                ecgStats: StrapStreamStats, accStats: StrapStreamStats, disconnects: Int, files: [String],
                setupWarnings: [String] = []) {
        self.deviceId = deviceId; self.name = name; self.batteryPercent = batteryPercent; self.deviceInfo = deviceInfo
        self.localTimeSetUnixNs = localTimeSetUnixNs; self.localTimeReadbackUnixNs = localTimeReadbackUnixNs
        self.ecg = ecg; self.acc = acc; self.rr = rr; self.ecgStats = ecgStats; self.accStats = accStats
        self.disconnects = disconnects; self.files = files; self.setupWarnings = setupWarnings
    }
}
