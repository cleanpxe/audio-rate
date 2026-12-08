// The instrument. Sequence: permission → configure session → snapshot + validate
// (blocked ⇒ metadata with faults, no recording) → tap → WAV. Any interruption or
// route change while recording stops the recording; a warning does not exist here.
import AVFoundation
import Foundation
import AudioRateCore

final class AudioCapture {
    var onLevel: ((Float) -> Void)?              // peak dBFS per buffer, main queue
    var audioFileName = BundlePaths.audioFileName  // per-role name set by CaptureSession before start()
    /// Display only: receives a COPY of each tap buffer (tap thread). Must return fast; never touches the WAV path.
    var onDisplaySamples: (([Float]) -> Void)?
    /// A route-change notice that left the same microphone in place (main queue); recording continues.
    var onRouteNotice: ((String) -> Void)?
    private var recordingPort = ""
    private var preparedInputUID: String?
    var onStopped: ((SessionMetadata) -> Void)?  // final metadata, main queue

    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var writer: WAVWriter?
    private let writeQueue = DispatchQueue(label: "com.cleanpxe.audiorate.capture.write")
    private var observers: [NSObjectProtocol] = []
    private var gainObservation: NSKeyValueObservation?
    private var pinnedGain: Double?                     // this mic's MicGain value; nil when iOS fixes the gain

    private var bundleURL: URL?
    private var metadata: SessionMetadata?
    private var startedAt: Date?
    private var isRecording = false

    // Tap-thread state; read from stop() only after the tap is removed.
    private var anchor: AudioAnchor?
    private var lastSampleTime: Int64?
    private var lastFrameLength: Int64 = 0
    private var buffers = 0
    private var dropouts = 0
    private var clipped = 0
    private var firstBufferHostTimeInvalid = false

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Permission

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    // MARK: Prepare (configure + validate)

    /// Configures the session and engine, snapshots the readbacks, validates, and
    /// writes metadata.json. Throws `readbacksFailed` when any hard-stop rule fires.
    func prepare(bundleURL: URL, forceWrongMode: Bool, microphone: SessionMicrophone,
                 motion: MotionReadbacks? = nil, strapConnected: Bool? = nil) throws -> CaptureReadbacks {
        self.bundleURL = bundleURL
        preparedInputUID = nil
        var prepared = false
        defer {
            if !prepared { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        }
        // Each call is labelled so a failure names the step (OSStatus alone is not a diagnosis).
        func step(_ name: String, _ body: () throws -> Void) throws {
            do { try body() } catch {
                // No readbacks exist yet, so no metadata can be written; do not leave an empty bundle behind.
                try? FileManager.default.removeItem(at: bundleURL)
                throw CaptureError.sessionConfigFailed("\(name): \(error.localizedDescription)")
            }
        }
        let selected = try AudioSessionSetup.configure(session, forceWrongMode: forceWrongMode,
                                                       microphone: microphone, step: step)
        let selectedUID = selected?.uid
        if let selectedUID, session.currentRoute.inputs.first?.uid == selectedUID {
            pinnedGain = try AudioSessionSetup.pinGain(session, step: step)
        } else {
            pinnedGain = nil
        }

        let engine = AVAudioEngine()
        do {
            try engine.inputNode.setVoiceProcessingEnabled(false)
        } catch {
            try? FileManager.default.removeItem(at: bundleURL)
            throw CaptureError.sessionConfigFailed("could not disable voice processing: \(error.localizedDescription)")
        }
        self.engine = engine

        var readbacks = SessionReadbacks.snapshot(session: session, engine: engine)
        readbacks.motion = motion
        readbacks.strapConnected = strapConnected
        readbacks.inputGainTarget = pinnedGain
        recordingPort = readbacks.routePortType
        var faults = readbacks.validate()
        if selected == nil {
            faults.append(.init(code: "selected_microphone_unavailable",
                                message: "\(microphone.rawValue) is unavailable. Connect it or change Microphone in Session."))
        } else if session.currentRoute.inputs.first?.uid != selectedUID {
            faults.append(.init(code: "selected_microphone_mismatch",
                                message: "Expected \(microphone.rawValue). iOS selected \(readbacks.routePortName)."))
        }
        var md = SessionMetadata(appVersion: appVersion, createdAt: Date(),
                                 bundleIdLocal: bundleURL.lastPathComponent,
                                 readbacks: readbacks, faults: faults)
        if !faults.isEmpty {
            md.endedBy = .error
            md.error = CaptureError.readbacksFailed(faults).description
        }
        try writeMetadata(md)
        metadata = md
        if !faults.isEmpty { throw CaptureError.readbacksFailed(faults) }
        preparedInputUID = selectedUID
        prepared = true
        return readbacks
    }

    // MARK: Start

    func verifyPreparedInput() throws {
        guard let preparedInputUID, session.currentRoute.inputs.first?.uid == preparedInputUID else {
            throw CaptureError.engineStartFailed("The selected microphone changed. Reconnect it or rerun the checks.")
        }
    }

    func start() throws {
        try verifyPreparedInput()
        guard let engine, let bundleURL, var md = metadata, md.faults.isEmpty else {
            throw CaptureError.engineStartFailed("prepare() did not succeed")
        }
        let format = engine.inputNode.inputFormat(forBus: 0)
        do {
            writer = try WAVWriter(url: bundleURL.appendingPathComponent(audioFileName),
                                   sampleRate: Int(format.sampleRate), channels: 1)
        } catch {
            throw CaptureError.writeFailed(error.localizedDescription)
        }

        anchor = nil; lastSampleTime = nil; lastFrameLength = 0
        buffers = 0; dropouts = 0; clipped = 0; firstBufferHostTimeInvalid = false

        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, when in
            self?.handle(buffer: buffer, when: when)
        }
        installObservers()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw CaptureError.engineStartFailed(error.localizedDescription)
        }
        startedAt = Date()
        isRecording = true
        md.audio = nil
        metadata = md
    }

    private func handle(buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        let frames = Int64(buffer.frameLength)
        if anchor == nil {
            if !when.isHostTimeValid || !when.isSampleTimeValid {
                firstBufferHostTimeInvalid = true
                DispatchQueue.main.async { [weak self] in
                    self?.stop(reason: .error, error: "first buffer has no valid host/sample time")
                }
                return
            }
            anchor = AudioAnchor(hostTimeNs: HostClock.nanoseconds(fromTicks: when.hostTime),
                                 sampleTime: when.sampleTime,
                                 sampleRate: when.sampleRate,
                                 systemUptimeS: ProcessInfo.processInfo.systemUptime)
        }
        if let last = lastSampleTime, when.sampleTime != last + lastFrameLength { dropouts += 1 }
        lastSampleTime = when.sampleTime
        lastFrameLength = frames
        buffers += 1

        guard let channel = buffer.floatChannelData?[0] else { return }
        let ptr = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        onDisplaySamples?(Array(ptr))
        let converted = Int16Conversion.convert(ptr)
        clipped += converted.clipped

        var peak: Float = 0
        for i in 0..<ptr.count { peak = max(peak, abs(ptr[i])) }
        let dbfs: Float = peak > 0 ? 20 * log10(peak) : -120
        DispatchQueue.main.async { [weak self] in self?.onLevel?(dbfs) }

        writeQueue.async { [weak self] in
            guard let self, let writer = self.writer, !writer.isClosed else { return }
            do { try writer.append(converted.samples) } catch {
                DispatchQueue.main.async { self.stop(reason: .error, error: "write failed: \(error.localizedDescription)") }
            }
        }
    }

    // MARK: Stop

    func stop(reason: EndReason, error: String? = nil) {
        guard isRecording, let engine else { return }
        isRecording = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        removeObservers()

        let writer = self.writer
        writeQueue.sync {
            do { try writer?.close() } catch { /* reported below via metadata.error */ }
        }

        guard var md = metadata else { return }
        let rate = anchor?.sampleRate ?? metadata?.readbacks.sessionSampleRate ?? CaptureReadbacks.preferredSampleRate
        let frames = writer?.framesWritten ?? 0
        md.audioAnchor = anchor
        md.audio = AudioSummary(file: audioFileName, framesWritten: frames,
                                durationS: Double(frames) / rate, buffers: buffers,
                                dropouts: dropouts, clippedSamples: clipped)
        md.endedBy = reason
        md.error = error
        if let writer, !writer.isClosed { md.error = (error ?? "") + " (wav not closed)" }
        do { try writeMetadata(md) } catch { md.error = (md.error ?? "") + " metadata write failed" }
        metadata = md
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        self.writer = nil
        DispatchQueue.main.async { [weak self] in self?.onStopped?(md) }
    }

    // MARK: Observers

    private func installObservers() {
        let nc = NotificationCenter.default
        // iOS may move a settable gain mid-session. Log it as a note event and put it back.
        gainObservation = session.observe(\.inputGain, options: [.old, .new]) { [weak self] s, change in
            let old = Double(change.oldValue ?? 0), new = Double(change.newValue ?? 0)
            DispatchQueue.main.async {
                guard let self, self.isRecording, s.isInputGainSettable, let target = self.pinnedGain,
                      abs(new - target) > CaptureReadbacks.inputGainTolerance else { return }
                try? s.setInputGain(Float(target))
                self.onRouteNotice?(String(format: "input gain changed %.3f → %.3f; re-pinned to %.2f (now %.3f)",
                                           old, new, target, Double(s.inputGain)))
            }
        }
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            guard let self, self.isRecording,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            self.stop(reason: .interruption, error: nil)
        })
        // Stop only if the INPUT changed (09-29 11:01: a reason-4 "override" notice ended a run at 0 s with the
        // same built-in mic in place). A harmless notice becomes a note event and the recording continues.
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            guard let self, self.isRecording else { return }
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reason = RouteChangePolicy.reasonName(Int(raw))
            let newPort = self.session.currentRoute.inputs.first?.portType.rawValue
            if self.session.currentRoute.inputs.first?.uid != self.preparedInputUID ||
                RouteChangePolicy.shouldStop(originalPort: self.recordingPort, newPort: newPort) {
                self.stop(reason: .routeChange, error: "route change (\(reason)): input is now \(AudioSessionSetup.currentPortName(self.session)) (\(newPort ?? "none"))")
            } else {
                self.onRouteNotice?("route change (\(reason)), input unchanged: \(newPort ?? "?")")
            }
        })
        // If the hardware configuration really changed, AVAudioEngine stops itself and the tap goes silent.
        // Never record silence without saying so: treat it as an error stop.
        if let engine {
            observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self, self.isRecording else { return }
                self.stop(reason: .error, error: "audio engine configuration changed; the engine stopped (route \(self.session.currentRoute.inputs.first?.portType.rawValue ?? "none"))")
            })
        }
    }

    private func removeObservers() {
        gainObservation?.invalidate(); gainObservation = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    // MARK: Metadata

    private func writeMetadata(_ md: SessionMetadata) throws {
        guard let bundleURL else { throw CaptureError.writeFailed("no bundle URL") }
        do { try md.write(to: bundleURL.appendingPathComponent(BundlePaths.metadataFileName)) }
        catch { throw CaptureError.writeFailed(error.localizedDescription) }
    }
}
