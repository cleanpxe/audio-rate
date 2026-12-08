// Coordinates the instruments: every start starts them all, every stop (user, interruption,
// route change, write error, abort) stops them all, writes ONE metadata.json and closes the bundle.
import Foundation
import AudioRateCore

final class CaptureSession {
    private let audio = AudioCapture()
    private let motion = MotionLogger()
    let strap = StrapClient()   // connect/disconnect are independent of recording
    let events = EventMarks()
    let live = LiveFeed()       // display only: copies of audio and ECG
    private var sampleRate: Double = 48000
    var preflight: [PreflightItem]?   // set by the view model before start(); stored in metadata
    private var bundleURL: URL?
    private var setup: SessionSetup?
    private var audioFile = BundlePaths.audioFileName

    var onLevel: ((Float) -> Void)? {
        get { audio.onLevel }
        set { audio.onLevel = newValue }
    }
    var onStopped: ((SessionMetadata) -> Void)?

    init() {
        audio.onStopped = { [weak self] md in self?.finish(md) }
        audio.onDisplaySamples = { [weak self] samples in self?.live.audio(samples) }
        strap.onEcgPacket = { [weak self] times, uv in self?.live.ecg(times: times, uv: uv) }
        motion.onDisplayAcc = { [weak self] t, g in self?.live.acc(tNs: t, g: g) }
        audio.onRouteNotice = { [weak self] msg in try? self?.events.markRaw("note", note: msg) }
        motion.onWriteError = { [weak self] msg in self?.stop(reason: .error, error: msg) }
    }

    func requestPermission() async -> Bool { await audio.requestPermission() }

    func prepare(setup: SessionSetup, bundleURL: URL, forceWrongMode: Bool) throws -> CaptureReadbacks {
        self.setup = setup
        self.bundleURL = bundleURL
        audioFile = BundlePaths.audioFileName(role: setup.phoneRole)
        audio.audioFileName = audioFile
        motion.fileName = BundlePaths.imuFileName(role: setup.phoneRole)
        let motionReadbacks = motion.prepare()
        let readbacks = try audio.prepare(bundleURL: bundleURL, forceWrongMode: forceWrongMode,
                                          microphone: setup.microphone, motion: motionReadbacks, strapConnected: strap.isReady)
        sampleRate = readbacks.sessionSampleRate
        return readbacks
    }

    /// Events → motion → strap (if ready) → audio; then the first mark.
    func start() throws {
        guard let bundleURL else { throw CaptureError.engineStartFailed("prepare() did not run") }
        try audio.verifyPreparedInput()
        live.reset(sampleRate: sampleRate)
        try events.open(bundleURL: bundleURL)
        try motion.start(bundleURL: bundleURL)
        if strap.isReady {
            do { try strap.startRecording(bundleURL: bundleURL) } catch { _ = motion.stop(); _ = try? events.close(); throw error }
        }
        do { try audio.start() } catch {
            _ = strap.stopRecording(); _ = motion.stop(); _ = try? events.close()
            throw error
        }
        try events.markRaw("recording_start")
    }

    func stop(reason: EndReason, error: String?) {
        audio.stop(reason: reason, error: error)   // → onStopped → finish(md)
    }

    private func finish(_ md: SessionMetadata) {
        var merged = md
        merged.strap = strap.stopRecording()   // FIRST: terminates ECG/ACC on the H10 (known issue #2)
        merged.imu = motion.stop()
        do { merged.events = try events.close() } catch { merged.error = (merged.error ?? "") + " events close failed: \(error.localizedDescription)" }
        merged.session = setup
        merged.preflight = preflight
        guard let bundleURL else { onStopped?(merged); return }
        do { try merged.write(to: bundleURL.appendingPathComponent(BundlePaths.metadataFileName)) }
        catch { merged.error = (merged.error ?? "") + " metadata rewrite failed: \(error.localizedDescription)" }
        do { try SessionBundle.finalise(bundleURL: bundleURL, sessionId: bundleURL.lastPathComponent, audioFile: audioFile) }
        catch {
            merged.error = (merged.error ?? "") + " finalise failed: \(error.localizedDescription)"
            try? merged.write(to: bundleURL.appendingPathComponent(BundlePaths.metadataFileName))   // no ready.json in this case, by design
        }
        onStopped?(merged)
    }
}
