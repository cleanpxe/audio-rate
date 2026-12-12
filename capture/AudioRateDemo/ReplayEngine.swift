// `-demoFake 1 -demoReplay /path/to/audio_A.wav` (DEBUG builds only): the real FR1201R chain, fed from a recorded
// session's WAV instead of the microphone, so the screens can be checked against a known recording in the Simulator.
// The file is read in place (a Simulator app can read the Mac's files); nothing is copied into the app or the repo.
//
// The app's flow and the recording's protocol do not line up, so the replay makes two jumps (stated in the mic line):
//   - it starts `restS` seconds before `-demoReplayRestEndS` (the recording's rest end), so the app's timed rest hears
//     the end of the recorded seated rest;
//   - at Start workout it jumps to `-demoReplayWorkoutS` (the recording's warm-up start), skipping the reference tone,
//     claps and practice in between.
// Between the app's rest end and Start workout (the counts and Ready screens) the last 60 s of the recorded rest is fed
// again in a loop, so the chain hears a seated person, not the recording's tone and claps, however long that takes.
// Chain time stays continuous across the loop and the jump. `-demoSpeed N` feeds N seconds of audio per second.
#if DEBUG
import Foundation
import AudioRateCore

enum ReplayError: Error { case notPCM16Mono48k, noData }

final class ReplayEngine: ReadingEngine, @unchecked Sendable {
    private let chain: DemoChain
    private let file: FileHandle
    private let dataStart: UInt64
    private let dataFrames: Int
    private let workoutFrame: Int
    private let restEndFrame: Int
    /// Set at rest_end, cleared by a rest that runs again and at Start workout.
    private var looping = false
    private let speed: Double
    private var frame: Int
    private var timer: DispatchSourceTimer?
    static let rate = 48000

    init(url: URL, model: TreeModel, restS: Double, restEndS: Double, workoutS: Double, speed: Double) throws {
        chain = try DemoChain(sampleRate: Self.rate, model: model, restReferenceS: restS)
        file = try FileHandle(forReadingFrom: url)
        // RIFF chunks: find "fmt " (must be 16-bit mono PCM at 48 kHz) and "data".
        var offset: UInt64 = 12, start: UInt64?, bytes = 0, ok = false
        while let h = try Self.read(file, at: offset, count: 8), h.count == 8 {
            let id = String(decoding: h[0..<4], as: UTF8.self)
            let size = Int(h[4]) | Int(h[5]) << 8 | Int(h[6]) << 16 | Int(h[7]) << 24
            if id == "fmt ", let f = try Self.read(file, at: offset + 8, count: 16), f.count == 16 {
                let channels = Int(f[2]) | Int(f[3]) << 8, bits = Int(f[14]) | Int(f[15]) << 8
                let rate = Int(f[4]) | Int(f[5]) << 8 | Int(f[6]) << 16 | Int(f[7]) << 24
                ok = f[0] == 1 && channels == 1 && bits == 16 && rate == Self.rate
            }
            if id == "data" { start = offset + 8; bytes = size; break }
            offset += 8 + UInt64(size + size % 2)
        }
        guard ok else { throw ReplayError.notPCM16Mono48k }
        guard let start else { throw ReplayError.noData }
        dataStart = start
        dataFrames = bytes / 2
        frame = max(0, Int((restEndS - restS) * Double(Self.rate)))
        workoutFrame = Int(workoutS * Double(Self.rate))
        restEndFrame = Int(restEndS * Double(Self.rate))
        self.speed = speed
    }

    private static func read(_ f: FileHandle, at offset: UInt64, count: Int) throws -> [UInt8]? {
        try f.seek(toOffset: offset)
        return try f.read(upToCount: count).map { [UInt8]($0) }
    }

    override var elapsedS: Double { chain.elapsedS }
    override var readings: [DemoReading] { chain.readings }

    override func begin() {
        let tick = 0.05
        let s = DispatchSource.makeTimerSource(queue: queue)
        s.schedule(deadline: .now() + tick, repeating: tick)
        s.setEventHandler { [weak self] in self?.advance(tick) }
        timer = s
        s.resume()
    }

    override func end() { timer?.cancel(); timer = nil; try? file.close() }

    override func take(_ label: String) -> UInt64 {
        chain.mark(label)
        if label == "rest_end" { looping = true }
        return HostClock.nowNanoseconds()
    }

    override func startWorkout() throws {
        try chain.startWorkout()
        looping = false
        frame = workoutFrame
    }

    override func restExtended() { chain.restExtended(); looping = false; frame = max(0, restEndFrame - 60 * Self.rate) }

    /// Feeds `dt x speed` seconds of the file to the chain. Past the end of the file nothing more is fed.
    private func advance(_ dt: Double) {
        if looping, frame >= restEndFrame { frame = max(0, restEndFrame - 60 * Self.rate) }
        let n = min(Int(dt * speed * Double(Self.rate)), dataFrames - frame)
        guard n > 0, let raw = try? Self.read(file, at: dataStart + UInt64(frame * 2), count: n * 2), raw.count == n * 2 else { return }
        frame += n
        let pcm = raw.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        var sum = 0.0
        for v in pcm { let x = Double(v) / 32768; sum += x * x }
        let level = Float(10 * log10(max(sum / Double(n), 1e-12)))
        let rs = (try? chain.append(pcm)) ?? []
        publish(rs, usable: rs.isEmpty ? nil : chain.usableRestReadings, failed: false)
        onUpdate?(EngineUpdate(readings: [], elapsedS: elapsedS, usable: nil, failed: false, levelDbfs: level))
    }
}
#endif
