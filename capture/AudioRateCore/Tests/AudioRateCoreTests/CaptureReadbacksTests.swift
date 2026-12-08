import XCTest
@testable import AudioRateCore

final class CaptureReadbacksTests: XCTestCase {
    static let allGood = CaptureReadbacks(
        sessionSampleRate: 16000, inputNodeSampleRate: 16000,
        routePortType: "MicrophoneBuiltIn", routePortName: "iPhone Microphone",
        mode: "AVAudioSessionModeMeasurement", category: "AVAudioSessionCategoryRecord",
        voiceProcessingEnabled: false, echoCancelledInputAvailable: false, echoCancelledInputEnabled: false,
        microphoneMode: "standard", inputGain: 1.0, inputGainSettable: false,
        inputChannels: 1, ioBufferDurationS: 0.256,
        deviceModel: "iPhone17,1", systemVersion: "26.6.2")

    private func codes(_ r: CaptureReadbacks) -> [String] { r.validate().map(\.code) }

    func testAllGoodHasNoFaults() {
        XCTAssertEqual(Self.allGood.validate(), [])
    }

    func testNative48kOnBothIsAllowed() {
        var r = Self.allGood; r.sessionSampleRate = 48000; r.inputNodeSampleRate = 48000
        XCTAssertEqual(codes(r), [])
    }

    func testSessionRate22050Fails() {
        var r = Self.allGood; r.sessionSampleRate = 22050
        XCTAssertEqual(codes(r), ["session_sample_rate", "sample_rate_mismatch"])
        XCTAssertTrue(r.validate()[0].message.contains("22050"))
    }

    func testInputNodeRate22050Fails() {
        var r = Self.allGood; r.inputNodeSampleRate = 22050
        XCTAssertEqual(codes(r), ["input_node_sample_rate", "sample_rate_mismatch"])
    }

    func testSessionAndInputNodeMustAgree() {
        var r = Self.allGood; r.sessionSampleRate = 48000  // input node still 16000
        XCTAssertEqual(codes(r), ["sample_rate_mismatch"])
    }

    func testBluetoothHFPFails() {
        var r = Self.allGood; r.routePortType = "BluetoothHFP"
        XCTAssertEqual(codes(r), ["route_port_type"])
    }

    func testWiredAndUSBAreAllowed() {
        var r = Self.allGood
        r.routePortType = "MicrophoneWired"; XCTAssertEqual(codes(r), [])
        r.routePortType = "USBAudio"; XCTAssertEqual(codes(r), [])
    }

    func testWrongModeFails() {
        var r = Self.allGood; r.mode = "AVAudioSessionModeDefault"
        XCTAssertEqual(codes(r), ["mode"])
    }

    func testWrongCategoryFails() {
        var r = Self.allGood; r.category = "AVAudioSessionCategoryPlayAndRecord"
        XCTAssertEqual(codes(r), ["category"])
    }

    func testVoiceProcessingFails() {
        var r = Self.allGood; r.voiceProcessingEnabled = true
        XCTAssertEqual(codes(r), ["voice_processing"])
    }

    func testEchoCancelledInputFails() {
        var r = Self.allGood; r.echoCancelledInputEnabled = true
        XCTAssertEqual(codes(r), ["echo_cancelled_input"])
    }

    func testEchoCancellationMerelyAvailableIsFine() {
        var r = Self.allGood; r.echoCancelledInputAvailable = true
        XCTAssertEqual(codes(r), [])
    }

    func testVoiceIsolationMicModeFails() {
        var r = Self.allGood; r.microphoneMode = "voiceIsolation"
        XCTAssertEqual(codes(r), ["microphone_mode"])
    }

    func testMultipleFaultsAllReported() {
        var r = Self.allGood
        r.sessionSampleRate = 22050; r.inputNodeSampleRate = 22050; r.routePortType = "BluetoothLE"; r.voiceProcessingEnabled = true
        XCTAssertEqual(codes(r), ["session_sample_rate", "input_node_sample_rate", "route_port_type", "voice_processing"])
    }

    func testJSONUsesSnakeCaseKeys() throws {
        let enc = JSONEncoder(); enc.keyEncodingStrategy = .convertToSnakeCase
        let json = String(decoding: try enc.encode(Self.allGood), as: UTF8.self)
        XCTAssertTrue(json.contains("\"session_sample_rate\""))
        XCTAssertTrue(json.contains("\"io_buffer_duration_s\""))
    }
    func testUSBRate44100IsAllowed() {
        var r = Self.allGood; r.sessionSampleRate = 44100; r.inputNodeSampleRate = 44100; r.routePortType = "USBAudio"
        XCTAssertEqual(r.validate().map(\.code), [])
    }
    func testPreferredRateIs48k() { XCTAssertEqual(CaptureReadbacks.preferredSampleRate, 48000) }
    func testSettableGainOffTheStudyValueFails() {
        var r = Self.allGood; r.routePortType = "MicrophoneWired"; r.inputGainSettable = true; r.inputGain = 0.6
        XCTAssertEqual(codes(r), ["input_gain_not_pinned"])
    }
    func testSettableGainAtTheStudyValuePasses() {
        var r = Self.allGood; r.routePortType = "MicrophoneWired"; r.inputGainSettable = true; r.inputGain = 0.7500001
        XCTAssertEqual(codes(r), [])
    }
    func testFixedGainIsNotJudged() {
        var r = Self.allGood; r.inputGainSettable = false; r.inputGain = 1.0
        XCTAssertEqual(codes(r), [])
    }
}
