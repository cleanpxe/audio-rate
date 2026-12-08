// Raw accelerometer + gyroscope at 100 Hz → imu_A.csv (t_ns,sensor,x,y,z).
// t_ns is CMLogItem.timestamp × 1e9: seconds since boot on the mach axis, the
// same axis as AudioAnchor.hostTimeNs. Units are Apple's (g, rad/s): no conversion.
import CoreMotion
import Foundation
import AudioRateCore

final class MotionLogger {
    let requestedHz: Double = 100
    var fileName = BundlePaths.imuFileName   // per-role name set by CaptureSession before start()
    var onWriteError: ((String) -> Void)?   // main queue, once
    /// Display only: (t_ns, |a| in g) per accelerometer sample, on the motion queue.
    var onDisplayAcc: ((UInt64, Double) -> Void)?

    private let manager = CMMotionManager()   // the app's single instance
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.cleanpxe.audiorate.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    private var writer: CSVWriter?
    private var acc = ImuStatsAccumulator()
    private var gyr = ImuStatsAccumulator()
    private var errors = 0
    private var startHostNs: UInt64 = 0
    private var writeFailed = false
    private var intervalNs: UInt64 { UInt64(1e9 / requestedHz) }

    func prepare() -> MotionReadbacks {
        MotionReadbacks(accelerometerAvailable: manager.isAccelerometerAvailable,
                        gyroAvailable: manager.isGyroAvailable,
                        requestedHz: requestedHz)
    }

    func start(bundleURL: URL) throws {
        acc = ImuStatsAccumulator(); gyr = ImuStatsAccumulator(); errors = 0; writeFailed = false
        do {
            writer = try CSVWriter(url: bundleURL.appendingPathComponent(fileName),
                                   header: ["t_ns", "sensor", "x", "y", "z"])
        } catch {
            throw CaptureError.writeFailed("imu_A.csv: \(error.localizedDescription)")
        }
        manager.accelerometerUpdateInterval = 1.0 / requestedHz
        manager.gyroUpdateInterval = 1.0 / requestedHz
        startHostNs = HostClock.nowNanoseconds()
        manager.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
            guard let self else { return }
            guard let d = data else { self.errors += 1; return }
            self.acc.add(tNs: UInt64(d.timestamp * 1e9), expectedIntervalNs: self.intervalNs)
            let a = d.acceleration
            self.onDisplayAcc?(UInt64(d.timestamp * 1e9), (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot())
            self.write(t: d.timestamp, sensor: "acc", d.acceleration.x, d.acceleration.y, d.acceleration.z)
        }
        manager.startGyroUpdates(to: queue) { [weak self] data, _ in
            guard let self else { return }
            guard let d = data else { self.errors += 1; return }
            self.gyr.add(tNs: UInt64(d.timestamp * 1e9), expectedIntervalNs: self.intervalNs)
            self.write(t: d.timestamp, sensor: "gyr", d.rotationRate.x, d.rotationRate.y, d.rotationRate.z)
        }
    }

    private func write(t: TimeInterval, sensor: String, _ x: Double, _ y: Double, _ z: Double) {
        guard let writer, !writeFailed else { return }
        do {
            try writer.write(row: [String(UInt64(t * 1e9)), sensor,
                                   String(format: "%.6f", x), String(format: "%.6f", y), String(format: "%.6f", z)])
        } catch {
            writeFailed = true
            let msg = "imu write failed: \(error.localizedDescription)"
            DispatchQueue.main.async { [weak self] in self?.onWriteError?(msg) }
        }
    }

    /// Stops both sensors, closes the CSV and returns the summary (nil if start() never ran).
    func stop() -> ImuSummary? {
        manager.stopAccelerometerUpdates()
        manager.stopGyroUpdates()
        queue.waitUntilAllOperationsAreFinished()
        guard let writer else { return nil }
        do { try writer.close() } catch { errors += 1 }
        self.writer = nil
        let a = acc.stats(), g = gyr.stats()
        let delta: Double? = a.firstTNs.map { Double(Int64(bitPattern: $0 &- startHostNs)) / 1e6 }
        return ImuSummary(file: fileName, requestedHz: requestedHz, acc: a, gyr: g,
                          startHostNs: startHostNs, clockDeltaMs: delta, errors: errors)
    }
}
