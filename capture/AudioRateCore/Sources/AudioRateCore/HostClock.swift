// One clock for everything (repo CLAUDE.md non-negotiable 5).
// mach_absolute_time is what AVAudioTime.hostTime, CMLogItem.timestamp and
// ProcessInfo.systemUptime derive from; AudioAnchor pins the audio sample
// index to it so every other stream can be placed on the audio timeline.
import Foundation
import Darwin

public enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Raw mach ticks now.
    public static func nowTicks() -> UInt64 { mach_absolute_time() }

    /// Converts mach ticks to nanoseconds without overflowing the intermediate product.
    public static func nanoseconds(fromTicks ticks: UInt64) -> UInt64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom)
        let quotient = ticks / denom
        let remainder = ticks % denom
        return quotient * numer + (remainder * numer) / denom
    }

    public static func seconds(fromTicks ticks: UInt64) -> Double {
        Double(nanoseconds(fromTicks: ticks)) / 1e9
    }

    public static func nowNanoseconds() -> UInt64 { nanoseconds(fromTicks: nowTicks()) }
}

/// The audio stream's anchor on the host clock: the first tap buffer's host time
/// and sample time, plus the sample rate actually in force. `systemUptimeS` is
/// logged at the same instant so the mach-vs-systemUptime agreement can be
/// checked offline once the IMU is logged (scaffold §3 [VERIFY]).
public struct AudioAnchor: Codable, Equatable {
    public var hostTimeNs: UInt64
    public var sampleTime: Int64
    public var sampleRate: Double
    public var systemUptimeS: Double

    public init(hostTimeNs: UInt64, sampleTime: Int64, sampleRate: Double, systemUptimeS: Double) {
        self.hostTimeNs = hostTimeNs
        self.sampleTime = sampleTime
        self.sampleRate = sampleRate
        self.systemUptimeS = systemUptimeS
    }

    /// Sample index (may be fractional or negative) at a host time.
    public func sampleIndex(forHostTimeNs ns: UInt64) -> Double {
        let deltaNs = Int64(bitPattern: ns &- hostTimeNs)  // signed difference, wrap-safe
        return Double(sampleTime) + Double(deltaNs) / 1e9 * sampleRate
    }

    /// Host time (ns) at which a sample index occurs.
    public func hostTimeNs(forSampleIndex index: Double) -> UInt64 {
        let deltaS = (index - Double(sampleTime)) / sampleRate
        let deltaNs = Int64((deltaS * 1e9).rounded())
        return UInt64(bitPattern: Int64(bitPattern: hostTimeNs) &+ deltaNs)
    }
}
