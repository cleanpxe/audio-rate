// The readbacks are the evidence that the capture path is unprocessed
// (repo CLAUDE.md non-negotiable 3). validate() is pure so every rule is
// unit-tested here and re-checked in eval/check_capture.py with the same codes.
import Foundation

public struct CaptureFault: Codable, Equatable {
    public let code: String
    public let message: String
    public init(code: String, message: String) { self.code = code; self.message = message }
}

public struct CaptureReadbacks: Codable, Equatable {
    public var sessionSampleRate: Double
    public var inputNodeSampleRate: Double
    public var routePortType: String
    public var routePortName: String
    public var mode: String
    public var category: String
    public var voiceProcessingEnabled: Bool
    public var echoCancelledInputAvailable: Bool
    public var echoCancelledInputEnabled: Bool
    public var microphoneMode: String
    public var inputGain: Double
    public var inputGainSettable: Bool
    public var inputChannels: Int
    public var ioBufferDurationS: Double
    public var deviceModel: String
    public var systemVersion: String
    /// Present once MotionLogger has been prepared; absent in v0 bundles.
    public var motion: MotionReadbacks? = nil
    /// Informational: a strap is optional for a recording (never a fault).
    public var strapConnected: Bool? = nil
    /// The pinned gain this mic should be at (MicGain table), recorded for settable routes; nil when iOS fixes it.
    public var inputGainTarget: Double? = nil

    public init(sessionSampleRate: Double, inputNodeSampleRate: Double,
                routePortType: String, routePortName: String,
                mode: String, category: String,
                voiceProcessingEnabled: Bool, echoCancelledInputAvailable: Bool, echoCancelledInputEnabled: Bool,
                microphoneMode: String, inputGain: Double, inputGainSettable: Bool,
                inputChannels: Int, ioBufferDurationS: Double,
                deviceModel: String, systemVersion: String) {
        self.sessionSampleRate = sessionSampleRate
        self.inputNodeSampleRate = inputNodeSampleRate
        self.routePortType = routePortType
        self.routePortName = routePortName
        self.mode = mode
        self.category = category
        self.voiceProcessingEnabled = voiceProcessingEnabled
        self.echoCancelledInputAvailable = echoCancelledInputAvailable
        self.echoCancelledInputEnabled = echoCancelledInputEnabled
        self.microphoneMode = microphoneMode
        self.inputGain = inputGain
        self.inputGainSettable = inputGainSettable
        self.inputChannels = inputChannels
        self.ioBufferDurationS = ioBufferDurationS
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
    }

    /// Decision 2026-09-23: modern iPhone built-in mics pin the session at 48 kHz and
    /// refuse 16 kHz (iPhone 16, iOS 26.6.2). The phone records the native rate
    /// untouched; a fixed decimator in `features/` derives 16 kHz for the frozen
    /// front end. 48 kHz is requested (the rate the built-in mic grants anyway); USB mics
    /// such as USB-C EarPods may grant 44.1 kHz instead (09-29), which the resampler handles
    /// the same way. Any other rate, or a session/input-node disagreement, is a fault.
    public static let preferredSampleRate: Double = 48000
    public static let allowedSampleRates: Set<Double> = [16000, 44100, 48000]
    static let allowedRatesText = "16000, 44100 or 48000"
    /// Level is signal, so a settable input gain is pinned — since 2026-10-14 per mic model (MicGain), not one
    /// study value for every mic. The built-in mic is fixed at 1.0 by iOS and not judged. Kept as the default.
    public static let studyInputGain: Double = MicGain.defaultGain
    public static let inputGainTolerance: Double = 0.01
    public static let allowedPortTypes: Set<String> = ["MicrophoneBuiltIn", "MicrophoneWired", "USBAudio"]
    public static let requiredMode = "AVAudioSessionModeMeasurement"
    public static let requiredCategory = "AVAudioSessionCategoryRecord"
    public static let requiredMicrophoneMode = "standard"

    /// Hard-stop rules. Empty result = recording may start.
    public func validate(gainTable: [MicGain.Entry] = MicGain.table) -> [CaptureFault] {
        var faults: [CaptureFault] = []
        if !Self.allowedSampleRates.contains(sessionSampleRate) {
            faults.append(.init(code: "session_sample_rate",
                                message: "session sample rate \(Int(sessionSampleRate)) is not \(Self.allowedRatesText)"))
        }
        if !Self.allowedSampleRates.contains(inputNodeSampleRate) {
            faults.append(.init(code: "input_node_sample_rate",
                                message: "input node sample rate \(Int(inputNodeSampleRate)) is not \(Self.allowedRatesText)"))
        }
        if sessionSampleRate != inputNodeSampleRate {
            faults.append(.init(code: "sample_rate_mismatch",
                                message: "session rate \(Int(sessionSampleRate)) ≠ input node rate \(Int(inputNodeSampleRate))"))
        }
        if !Self.allowedPortTypes.contains(routePortType) {
            faults.append(.init(code: "route_port_type",
                                message: "input route \(routePortType) (\(routePortName)) is not a built-in, wired or USB mic"))
        }
        if mode != Self.requiredMode {
            faults.append(.init(code: "mode", message: "session mode \(mode) ≠ \(Self.requiredMode)"))
        }
        if category != Self.requiredCategory {
            faults.append(.init(code: "category", message: "session category \(category) ≠ \(Self.requiredCategory)"))
        }
        if voiceProcessingEnabled {
            faults.append(.init(code: "voice_processing", message: "input node voice processing is enabled"))
        }
        if echoCancelledInputEnabled {
            faults.append(.init(code: "echo_cancelled_input", message: "echo-cancelled input is enabled"))
        }
        if microphoneMode != Self.requiredMicrophoneMode {
            faults.append(.init(code: "microphone_mode", message: "microphone mode \(microphoneMode) ≠ standard"))
        }
        let target = MicGain.studyGain(forPortName: routePortName, table: gainTable)
        if inputGainSettable && abs(inputGain - target) > Self.inputGainTolerance {
            faults.append(.init(code: "input_gain_not_pinned",
                                message: String(format: "input gain %.3f is settable but not %.2f, the pinned gain for %@", inputGain, target, routePortName)))
        }
        if let m = motion, !m.accelerometerAvailable || !m.gyroAvailable {
            faults.append(.init(code: "motion_unavailable",
                                message: "IMU unavailable (accelerometer: \(m.accelerometerAvailable), gyro: \(m.gyroAvailable))"))
        }
        return faults
    }
}
