import XCTest
@testable import AudioRateCore

final class MicGainTests: XCTestCase {
    private let table: [MicGain.Entry] = [.init(match: "EarPods", gain: 0.4), .init(match: "Razer Kraken", gain: 0.75)]

    func testLookupMatchesTheRouteNameCaseInsensitively() {
        XCTAssertEqual(MicGain.studyGain(forPortName: "EarPods Microphone", table: table), 0.4)
        XCTAssertEqual(MicGain.studyGain(forPortName: "earpods microphone", table: table), 0.4)
        XCTAssertEqual(MicGain.studyGain(forPortName: "Razer Kraken Ultimate", table: table), 0.75)
    }

    func testUnknownMicFallsBackToTheDefault() {
        XCTAssertEqual(MicGain.studyGain(forPortName: "USB Audio CODEC", table: table), MicGain.defaultGain)
    }

    func testTheShippedTableHasTheStudyMics() {
        XCTAssertEqual(MicGain.table.map(\.match), ["EarPods", "Razer Kraken"])
        XCTAssertTrue(MicGain.table.allSatisfy { (0.0...1.0).contains($0.gain) })
    }

    func testReadbacksPinTheMicsOwnGain() {
        var r = CaptureReadbacksTests.allGood
        r.routePortType = "USBAudio"; r.routePortName = "EarPods Microphone"; r.inputGainSettable = true
        r.inputGain = 0.4
        XCTAssertEqual(r.validate(gainTable: table).map(\.code), [])
        r.inputGain = 0.75                               // the old single study value is wrong for EarPods now
        XCTAssertEqual(r.validate(gainTable: table).map(\.code), ["input_gain_not_pinned"])
        XCTAssertTrue(r.validate(gainTable: table)[0].message.contains("EarPods Microphone"))
        XCTAssertTrue(r.validate(gainTable: table)[0].message.contains("0.40"))
    }

    func testTargetGainIsRecordedForSettableRoutesOnly() {
        var r = CaptureReadbacksTests.allGood
        XCTAssertNil(r.inputGainTarget)                  // built-in mic: iOS fixes the gain
        r.routePortName = "EarPods Microphone"; r.inputGainSettable = true
        r.inputGainTarget = MicGain.studyGain(forPortName: r.routePortName)
        let json = String(data: try! JSONEncoder().encode(r), encoding: .utf8)!
        XCTAssertTrue(json.contains("inputGainTarget"))
    }
}
