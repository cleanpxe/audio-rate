import XCTest
@testable import AudioRateCore

final class SessionSetupTests: XCTestCase {
    func testValidSetup() {
        let s = SessionSetup(participantCode: "P07", phoneRole: .B, placement: .handlebarMount, distanceCm: 60, experimenter: "XX", note: "")
        XCTAssertEqual(s.validate(), [])
    }
    func testTestCodeIsValid() {
        XCTAssertEqual(SessionSetup(participantCode: "TEST", phoneRole: .A, placement: .desk, distanceCm: nil, experimenter: "XX", note: "").validate(), [])
    }
    func testBadCodeAndInitials() {
        let s = SessionSetup(participantCode: "Alex", phoneRole: .A, placement: .desk, distanceCm: 900, experimenter: "Alexander", note: "")
        XCTAssertEqual(s.validate(), ["participant code must be TEST or Pxx", "experimenter must be 1–4 initials", "distance must be 0–500 cm"])
    }
    func testMicrophoneChoiceKeepsPlacementAndRouteConsistent() {
        var setup = SessionSetup(participantCode: "TEST", phoneRole: .A, placement: .pocket,
                                 distanceCm: nil, experimenter: "XX", note: "")
        setup.microphone = .iPhone
        XCTAssertEqual(setup.placement, .pocket)
        setup.microphone = .earPods
        XCTAssertEqual(setup.placement, .earpods)
        XCTAssertTrue(setup.microphone.matches(portType: "USBAudio", portName: "EarPods (USB-C)"))
        XCTAssertFalse(setup.microphone.matches(portType: "USBAudio", portName: "USB Boom"))
        XCTAssertFalse(setup.microphone.matches(portType: "BluetoothHFP", portName: "AirPods"))
        setup.microphone = .external
        XCTAssertEqual(setup.placement, .boom)
        XCTAssertTrue(setup.microphone.matches(portType: "USBAudio", portName: "USB Boom"))
        XCTAssertFalse(setup.microphone.matches(portType: "USBAudio", portName: "EarPods (USB-C)"))
        XCTAssertFalse(setup.microphone.matches(portType: "MicrophoneBuiltIn", portName: "iPhone"))
        setup.microphone = .iPhone
        XCTAssertEqual(setup.placement, .desk)
        XCTAssertTrue(setup.microphone.matches(portType: "MicrophoneBuiltIn", portName: "iPhone"))
    }

    func testSnakeCaseJSON() throws {
        let s = SessionSetup(participantCode: "P01", phoneRole: .A, placement: .handlebarMount, distanceCm: 12.5, experimenter: "RC", note: "n")
        let json = String(decoding: try SessionMetadata.encoder().encode(s), as: UTF8.self)
        XCTAssertTrue(json.contains("\"participant_code\" : \"P01\""))
        XCTAssertTrue(json.contains("\"phone_role\" : \"A\""))
        XCTAssertTrue(json.contains("\"placement\" : \"handlebar_mount\""))
        XCTAssertTrue(json.contains("\"distance_cm\" : 12.5"))
        XCTAssertEqual(try SessionMetadata.decoder().decode(SessionSetup.self, from: Data(json.utf8)), s)
    }
    func testEarPodsPlacementRoundTrips() throws {
        let s = SessionSetup(participantCode: "TEST", phoneRole: .A, placement: .earpods, distanceCm: 12, experimenter: "XX", note: "")
        let json = String(decoding: try SessionMetadata.encoder().encode(s), as: UTF8.self)
        XCTAssertTrue(json.contains("\"placement\" : \"earpods\""))
        XCTAssertEqual(try SessionMetadata.decoder().decode(SessionSetup.self, from: Data(json.utf8)), s)
    }
}
