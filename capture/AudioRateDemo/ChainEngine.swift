// The chain side of a demo session (Ruling R9): everything here runs on one serial utility queue, never on the audio
// tap thread and never on main. The session hands work to `queue` and gets results back on main.
import Foundation
import AudioRateCore

struct EngineUpdate {
    var readings: [DemoReading]
    var elapsedS: Double
    /// Set when new readings arrived.
    var usable: Int?
    var failed: Bool
    /// The fake session's level meter; the real level comes from AudioCapture.
    var levelDbfs: Float? = nil
}

/// Base for the real and the fake engine. Every method except `ChainEngine.feed` must be called on `queue`.
class ReadingEngine: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.cleanpxe.audiorate.demo.chain", qos: .utility)
    /// Called on `queue`.
    var onUpdate: ((EngineUpdate) -> Void)?
    /// Host time each mark was stamped at, by the session's mark id.
    private(set) var stamps: [Int: UInt64] = [:]
    private var log: CSVWriter?
    private var logError: String?

    var elapsedS: Double { 0 }
    var readings: [DemoReading] { [] }
    func begin() {}
    func end() {}
    func startWorkout() throws {}
    /// A timed rest runs again ("Rest one more minute"); see `DemoChain.restExtended()`.
    func restExtended() {}
    func hostNs(atElapsedS t: Double) -> UInt64 { HostClock.nowNanoseconds() }
    /// Marks held back for lack of audio are taken now (at the stop).
    func flushPending() {}

    /// Records the mark in the chain and calls `done` (on `queue`) with the host time of the audio position it was
    /// taken at.
    func mark(_ label: String, id: Int, done: @escaping (UInt64) -> Void) {
        let t = take(label)
        stamps[id] = t
        done(t)
    }

    /// Hands the label to the chain and returns the host time to stamp it with.
    func take(_ label: String) -> UInt64 { HostClock.nowNanoseconds() }

    func openLog(_ url: URL, inputNames: [String]) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        log = try CSVWriter(url: url, header: DemoLiveLog.header(inputNames: inputNames), flushThreshold: 0)
    }

    /// Logs the readings exactly as returned (as shown at the time), then reports them.
    func publish(_ rs: [DemoReading], usable: Int?, failed: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        for r in rs where logError == nil {
            do { try log?.write(row: DemoLiveLog.row(r)) } catch { logError = "\(error)" }
        }
        onUpdate?(EngineUpdate(readings: rs, elapsedS: elapsedS, usable: usable, failed: failed))
    }

    func closeLog() -> (readings: [DemoReading], error: String?) {
        dispatchPrecondition(condition: .onQueue(queue))
        do { try log?.close() } catch { logError = logError ?? "\(error)" }
        log = nil
        onUpdate = nil
        return (readings, logError)
    }
}

final class ChainEngine: ReadingEngine, @unchecked Sendable {
    private var chain: DemoChain?
    /// Host time of audio sample 0, estimated from the first tap buffer's arrival (arrival minus its duration). It
    /// stands in for AudioCapture's anchor, which is written to metadata.json only at stop; the error is the tap
    /// callback's latency (milliseconds) and is recorded in demo.json as anchor_error_ms.
    private(set) var anchorNs: UInt64?
    /// Marks requested before any audio arrived; taken once the first buffer is in, so none lands at elapsed 0.
    private var pending: [(label: String, id: Int, done: (UInt64) -> Void)] = []

    func configure(_ chain: DemoChain) { self.chain = chain }

    override var elapsedS: Double { chain?.elapsedS ?? 0 }
    override var readings: [DemoReading] { chain?.readings ?? [] }
    override func startWorkout() throws { try chain?.startWorkout() }
    override func restExtended() { chain?.restExtended() }

    override func mark(_ label: String, id: Int, done: @escaping (UInt64) -> Void) {
        guard anchorNs != nil else { pending.append((label, id, done)); return }
        super.mark(label, id: id, done: done)
    }

    override func take(_ label: String) -> UInt64 {
        chain?.mark(label)
        return hostNs(atElapsedS: elapsedS)
    }

    override func hostNs(atElapsedS t: Double) -> UInt64 {
        guard let a = anchorNs else { return HostClock.nowNanoseconds() }
        return a + UInt64((t * 1e9).rounded())
    }

    override func flushPending() {
        let waiting = pending
        pending = []
        for p in waiting { super.mark(p.label, id: p.id, done: p.done) }
    }

    /// Any thread (the tap): hands the copy to the queue, where it is quantised as the WAV writer does and measured.
    func feed(_ samples: [Float]) {
        let arrived = HostClock.nowNanoseconds()
        queue.async { [self] in
            guard let chain, onUpdate != nil else { return }
            if anchorNs == nil {
                let span = UInt64((Double(samples.count) / Double(chain.sampleRate) * 1e9).rounded())
                anchorNs = arrived > span ? arrived - span : 0
            }
            let pcm = samples.map(Int16Conversion.clamp)
            do {
                let rs = try chain.append(pcm)
                publish(rs, usable: rs.isEmpty ? nil : chain.usableRestReadings, failed: false)
            } catch {
                publish([], usable: nil, failed: true)
            }
            flushPending()
        }
    }
}
