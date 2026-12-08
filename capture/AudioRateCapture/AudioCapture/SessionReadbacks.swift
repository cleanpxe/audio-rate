// Reads the live session/engine state into the Core struct whose validate()
// decides whether recording may start. Nothing here decides; it only reports.
import AVFoundation
import UIKit
import AudioRateCore

enum SessionReadbacks {
    static func snapshot(session: AVAudioSession, engine: AVAudioEngine) -> CaptureReadbacks {
        let input = session.currentRoute.inputs.first
        // The echo-cancelled-input readbacks exist only from iOS 18.2. Below that the
        // API does not exist, so the feature cannot be on; report false and the
        // Python check sees false. The device's iOS version is logged alongside.
        var ecAvailable = false, ecEnabled = false
        if #available(iOS 18.2, *) {
            ecAvailable = session.isEchoCancelledInputAvailable
            ecEnabled = session.isEchoCancelledInputEnabled
        }
        let micMode: String
        switch AVCaptureDevice.preferredMicrophoneMode {
        case .standard: micMode = "standard"
        case .wideSpectrum: micMode = "wideSpectrum"
        case .voiceIsolation: micMode = "voiceIsolation"
        @unknown default: micMode = "unknown"
        }
        return CaptureReadbacks(
            sessionSampleRate: session.sampleRate,
            inputNodeSampleRate: engine.inputNode.inputFormat(forBus: 0).sampleRate,
            routePortType: input?.portType.rawValue ?? "none",
            routePortName: input?.portName ?? "none",
            mode: session.mode.rawValue,
            category: session.category.rawValue,
            voiceProcessingEnabled: engine.inputNode.isVoiceProcessingEnabled,
            echoCancelledInputAvailable: ecAvailable,
            echoCancelledInputEnabled: ecEnabled,
            microphoneMode: micMode,
            inputGain: Double(session.inputGain),
            inputGainSettable: session.isInputGainSettable,
            inputChannels: session.inputNumberOfChannels,
            ioBufferDurationS: session.ioBufferDuration,
            deviceModel: machineModel(),
            systemVersion: UIDevice.current.systemVersion)
    }

    /// e.g. "iPhone17,1" — the hardware identifier, not a user-set name.
    static func machineModel() -> String {
        var s = utsname()
        uname(&s)
        return withUnsafePointer(to: &s.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
    }
}
