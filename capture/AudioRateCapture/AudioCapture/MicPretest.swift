// Home › Mic pretest (2026-10-14): hear the mic exactly as a session will (AudioSessionSetup), watch the level
// and the rails live, and sweep the settable gain to find this mic's pinned value (MicGain table).
// Live statistics and spectrogram are kept in memory; audio is never written to disk.
import AVFoundation
import AudioRateCore

final class MicPretest: ObservableObject {
    enum Phase: Equatable { case off, listening, sweeping(gain: Double, secondsLeft: Int, settling: Bool), done, failed(String) }

    enum Input: String, CaseIterable, Identifiable {
        case wired = "Wired"
        case airPods = "AirPods"

        var id: Self { self }

        func matches(_ port: AVAudioSessionPortDescription) -> Bool {
            switch self {
            case .wired: return port.portType == .headsetMic || port.portType == .usbAudio
            case .airPods:
                guard port.portName.localizedCaseInsensitiveContains("AirPods") else { return false }
                if #available(iOS 26.0, *), port.bluetoothMicrophoneExtension != nil { return true }
                return port.portType == .bluetoothHFP
            }
        }
    }

    @Published private(set) var phase: Phase = .off
    @Published private(set) var portType = "—"
    @Published private(set) var portName = "—"
    @Published private(set) var gainSettable = false
    @Published private(set) var tableGain: Double?
    private var startingGain: Double?
    @Published private(set) var currentGain: Double = 0
    @Published private(set) var sampleRate: Double = 0
    @Published private(set) var highQualityBluetooth = false
    @Published private(set) var liveStats: PretestStats?
    @Published private(set) var gainError: String?
    private(set) var spectrumFeed: LiveFeed?
    @Published private(set) var steps: [PretestStep] = []
    @Published private(set) var recommendation: PretestAdvice.Recommendation?

    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var live: PretestStats?
    private var stepStats: PretestStats?
    private var sweepTask: Task<Void, Never>?
    private var liveTimer: Timer?
    private var ownsSession = false
    private var checkedPortUID: String?
    private var gainPortUID: String?
    private var runID: UUID?
    private var previousSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    var isRunning: Bool { engine != nil }

    func start(expectedInput: Input? = nil) {
        guard engine == nil else { return }
        portName = "—"
        portType = "—"
        sampleRate = 0
        liveStats = nil
        gainError = nil
        gainSettable = false
        highQualityBluetooth = false
        tableGain = nil
        startingGain = nil
        if expectedInput != nil {
            previousSession = (session.category, session.mode, session.categoryOptions)
        }
        ownsSession = true
        do {
            if expectedInput == .airPods {
                try configureAirPods()
            } else {
                try AudioSessionSetup.configure(session, step: configureStep)
            }
            if expectedInput != nil {
                try readVerifiedRoute(expectedInput)
            }
            if expectedInput != .airPods {
                gainPortUID = session.currentRoute.inputs.first?.uid
                tableGain = try AudioSessionSetup.pinGain(session, step: configureStep)
            }

            let engine = AVAudioEngine()
            if expectedInput != .airPods {
                try engine.inputNode.setVoiceProcessingEnabled(false)
            }
            let format = engine.inputNode.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw CaptureError.sessionConfigFailed("The mic did not provide an input format.")
            }
            sampleRate = format.sampleRate
            live = PretestStats(sampleRate: format.sampleRate)
            let feed = expectedInput == nil ? nil : LiveFeed()
            feed?.reset(sampleRate: sampleRate)
            spectrumFeed = feed
            let runID = UUID()
            self.runID = runID
            engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
                guard let ch = buffer.floatChannelData?[0] else { return }
                let samples = Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
                feed?.audio(samples)
                DispatchQueue.main.async {
                    guard let self, self.runID == runID else { return }
                    self.feed(samples)
                }
            }
            self.engine = engine
            try engine.start()
            try readVerifiedRoute(expectedInput)
            gainSettable = session.isInputGainSettable
            currentGain = Double(session.inputGain)
            if expectedInput == .airPods, gainSettable {
                startingGain = currentGain
                gainPortUID = checkedPortUID
            }
            phase = .listening
            liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.rollLiveWindow() }
        } catch {
            fail((error as? CaptureError)?.description ?? error.localizedDescription)
        }
    }

    private func configureStep(_ name: String, _ body: () throws -> Void) throws {
        do { try body() }
        catch { throw CaptureError.sessionConfigFailed("\(name): \(error.localizedDescription)") }
    }

    private func configureAirPods() throws {
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
        if #available(iOS 26.0, *) { options.insert(.bluetoothHighQualityRecording) }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setActive(true)
        let matches = session.availableInputs?.filter(Input.airPods.matches) ?? []
        guard let port = matches.first(where: { $0.uid == session.currentRoute.inputs.first?.uid })
            ?? (matches.count == 1 ? matches.first : nil) else {
            let message = matches.isEmpty
                ? "Connect and wear your AirPods, then try again. The Bluetooth input name must include AirPods."
                : "Connect only the AirPods you want to check, then try again."
            throw CaptureError.sessionConfigFailed(message)
        }
        try session.setPreferredInput(port)
    }

    private func readVerifiedRoute(_ expectedInput: Input?) throws {
        portName = AudioSessionSetup.currentPortName(session)
        portType = AudioSessionSetup.currentPortType(session)
        guard let port = session.currentRoute.inputs.first else {
            throw CaptureError.sessionConfigFailed("No active microphone.")
        }
        if let expectedInput, !expectedInput.matches(port) {
            throw CaptureError.sessionConfigFailed("Expected \(expectedInput.rawValue). iOS selected \(portName).")
        }
        if let startingPortUID = checkedPortUID ?? gainPortUID, startingPortUID != port.uid {
            throw CaptureError.sessionConfigFailed("The input changed while the check was starting. Try again.")
        }
        checkedPortUID = port.uid
        if #available(iOS 26.0, *), expectedInput == .airPods {
            highQualityBluetooth = port.bluetoothMicrophoneExtension?.highQualityRecording.isEnabled == true
        }
    }

    func checkRoute() {
        guard let checkedPortUID, let engine else { return }
        if session.currentRoute.inputs.first?.uid != checkedPortUID ||
            engine.inputNode.inputFormat(forBus: 0).sampleRate != sampleRate ||
            !engine.isRunning {
            fail("The mic route changed. Start a new check.")
        }
    }

    func interrupted() {
        guard checkedPortUID != nil else { return }
        fail("The mic check was interrupted. Start a new check.")
    }

    private func fail(_ message: String) {
        stop()
        phase = .failed(message)
    }

    func stop() {
        sweepTask?.cancel(); sweepTask = nil
        liveTimer?.invalidate(); liveTimer = nil
        checkedPortUID = nil
        runID = nil
        spectrumFeed = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        live = nil
        liveStats = nil
        stepStats = nil
        if ownsSession {
            if let g = resetGain, let gainPortUID, gainPortUID == session.currentRoute.inputs.first?.uid,
               session.isInputGainSettable {
                try? session.setInputGain(Float(g))
                currentGain = Double(session.inputGain)
            }
            if previousSession != nil { try? session.setPreferredInput(nil) }
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            if let (category, mode, options) = previousSession {
                try? session.setCategory(category, mode: mode, options: options)
            }
        }
        ownsSession = false
        gainPortUID = nil
        previousSession = nil
        phase = .off
    }

    var resetGain: Double? { tableGain ?? startingGain }

    var canAdjustGain: Bool {
        isRunning && gainSettable && resetGain != nil && sweepTask == nil
    }

    func applyTrialGain(_ gain: Double) {
        checkRoute()
        guard canAdjustGain, session.isInputGainSettable, (0...1).contains(gain) else { return }
        gainError = nil
        do {
            try session.setInputGain(Float(gain))
            liveStats = nil
            live = PretestStats(sampleRate: sampleRate)
        } catch {
            gainError = error.localizedDescription
        }
        currentGain = Double(session.inputGain)
    }

    /// Four gains × 15 s (PretestAdvice), each after 1 s to settle. Breathe as hard as in stage 4.
    func runSweep() {
        checkRoute()
        guard canAdjustGain, tableGain != nil else { return }
        steps = []; recommendation = nil
        gainError = nil
        sweepTask = Task { @MainActor [weak self] in
            for g in PretestAdvice.sweepGains {
                guard let self, !Task.isCancelled else { return }
                do { try self.session.setInputGain(Float(g)) }
                catch {
                    self.gainError = error.localizedDescription
                    self.cancelSweep()
                    return
                }
                self.currentGain = Double(self.session.inputGain)
                let actualGain = self.currentGain
                self.phase = .sweeping(gain: g, secondsLeft: Int(PretestAdvice.stepSeconds), settling: true)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self.stepStats = PretestStats(sampleRate: self.sampleRate)
                for left in stride(from: Int(PretestAdvice.stepSeconds), to: 0, by: -1) {
                    guard !Task.isCancelled else { return }
                    self.phase = .sweeping(gain: g, secondsLeft: left, settling: false)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                guard !Task.isCancelled else { return }
                if let s = self.stepStats { self.steps.append(PretestStep(gain: actualGain, stats: s)) }
                self.stepStats = nil
            }
            guard let self else { return }
            self.sweepTask = nil
            if let g = self.tableGain { self.applyTrialGain(g) }
            guard self.isRunning else { return }
            self.recommendation = PretestAdvice.recommend(self.steps)
            self.phase = .done
        }
    }

    func cancelSweep() {
        sweepTask?.cancel(); sweepTask = nil; stepStats = nil
        if let g = tableGain {
            let sweepError = gainError
            applyTrialGain(g)
            if gainError == nil { gainError = sweepError }
        }
        if engine != nil { phase = .listening }
    }

    func summaryText() -> String? {
        guard let r = recommendation else { return nil }
        return PretestAdvice.summary(mic: portName, portType: portType, device: SessionReadbacks.machineModel(), steps: steps, recommendation: r)
    }

    private func feed(_ samples: [Float]) {
        live?.add(samples)
        stepStats?.add(samples)
    }

    private func rollLiveWindow() {
        checkRoute()
        guard let l = live else { return }
        liveStats = l
        live = PretestStats(sampleRate: sampleRate)
    }

    deinit { sweepTask?.cancel(); liveTimer?.invalidate() }
}
