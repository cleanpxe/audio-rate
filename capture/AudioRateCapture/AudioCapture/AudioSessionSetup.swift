// The one place the capture audio session is configured, shared by AudioCapture (session bundles) and
// MicPretest (Home › Mic pretest), so the pretest hears the mic exactly as a session will (2026-10-14).
import AVFoundation
import AudioRateCore

enum AudioSessionSetup {
    typealias Step = (String, () throws -> Void) throws -> Void

    /// .record + .measurement, 48 kHz requested, mono. Pretests without a selection prefer an external mic.
    /// Every call is labelled through `step` so a failure names what failed.
    @discardableResult
    static func configure(_ session: AVAudioSession, forceWrongMode: Bool = false,
                          microphone: SessionMicrophone? = nil, step: Step) throws -> AVAudioSessionPortDescription? {
        // Debug lever for acceptance test 2: a deliberately wrong session configuration
        // must be caught by the readbacks and block recording. (A wrong *rate* request is
        // not usable as the lever: iOS silently grants the hardware rate instead.)
        try step(forceWrongMode ? "setCategory(.playAndRecord, .default) [debug]" : "setCategory(.record, .measurement)") {
            if forceWrongMode {
                try session.setCategory(.playAndRecord, mode: .default, options: [])
            } else {
                try session.setCategory(.record, mode: .measurement, options: [])
            }
        }
        try step("setPreferredSampleRate") {
            // Asked for, not guaranteed: iPhone 16 grants 48 kHz here. The readbacks record what was granted.
            try session.setPreferredSampleRate(CaptureReadbacks.preferredSampleRate)
        }
        try step("setActive(true)") { try session.setActive(true) }
        let inputs = session.availableInputs ?? []
        let selected: AVAudioSessionPortDescription?
        if let microphone {
            let matches = inputs.filter { microphone.matches(portType: $0.portType.rawValue, portName: $0.portName) }
            let activeUID = session.currentRoute.inputs.first?.uid
            selected = matches.first { $0.uid == activeUID } ?? matches.first
        } else {
            selected = inputs.first { $0.portType == .headsetMic || $0.portType == .usbAudio }
                ?? inputs.first { $0.portType == .builtInMic }
        }
        if let selected {
            try step("setPreferredInput") { try session.setPreferredInput(selected) }
        }
        // Channel count is negotiable only once the session is active
        // (maximumInputNumberOfChannels is undefined before that; -50 otherwise).
        try step("setPreferredInputNumberOfChannels(1)") {
            if session.maximumInputNumberOfChannels >= 1 {
                try session.setPreferredInputNumberOfChannels(1)
            }
        }
        return selected
    }

    static func currentPortName(_ session: AVAudioSession) -> String { session.currentRoute.inputs.first?.portName ?? "none" }
    static func currentPortType(_ session: AVAudioSession) -> String { session.currentRoute.inputs.first?.portType.rawValue ?? "none" }

    /// Level is signal: where the route lets the app set the gain, pin it to THIS mic's value (MicGain table).
    /// Returns the target, or nil when iOS fixes the gain (built-in mic). The readbacks then verify it.
    @discardableResult
    static func pinGain(_ session: AVAudioSession, step: Step) throws -> Double? {
        guard session.isInputGainSettable else { return nil }
        let target = MicGain.studyGain(forPortName: currentPortName(session))
        try step(String(format: "setInputGain(%.2f) for %@", target, currentPortName(session))) {
            try session.setInputGain(Float(target))
        }
        return target
    }
}
