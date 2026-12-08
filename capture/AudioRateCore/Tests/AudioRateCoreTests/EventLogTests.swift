import XCTest
@testable import AudioRateCore

final class EventLogTests: XCTestCase {
    func testWritesRowsWithQuotedNotesAndSummary() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ev-\(UUID().uuidString).csv")
        let log = try EventLogger(url: url)
        try log.mark("recording_start", atHostNs: 100)
        try log.mark("rest_start", atHostNs: 200)
        try log.mark("note", note: "fan on, \"loud\"", atHostNs: 300)
        try log.mark("aborted", note: "participant said stop", atHostNs: 400)
        let s = try log.close()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       "host_time_ns,label,note\n100,recording_start,\n200,rest_start,\n300,note,\"fan on, \"\"loud\"\"\"\n400,aborted,participant said stop\n")
        XCTAssertEqual(s, EventsSummary(file: "events.csv", count: 4, firstLabel: "recording_start", lastLabel: "aborted", aborted: true))
    }
    func testUnknownLabelIsRefused() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ev-\(UUID().uuidString).csv")
        let log = try EventLogger(url: url)
        XCTAssertThrowsError(try log.mark("Stage One", atHostNs: 1))
        XCTAssertEqual(try log.close().count, 0)
    }
}
