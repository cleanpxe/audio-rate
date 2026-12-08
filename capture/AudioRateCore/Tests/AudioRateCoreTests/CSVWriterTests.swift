import XCTest
@testable import AudioRateCore

final class CSVWriterTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("csv-\(UUID().uuidString).csv")
    }

    func testHeaderAndRowsExactBytes() throws {
        let url = tempURL()
        let w = try CSVWriter(url: url, header: ["t_ns", "sensor", "x", "y", "z"])
        try w.write(row: ["1", "acc", "0.100000", "-0.200000", "0.980000"])
        try w.write(row: ["2", "gyr", "0.000000", "0.000000", "0.000000"])
        try w.close()
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text, "t_ns,sensor,x,y,z\n1,acc,0.100000,-0.200000,0.980000\n2,gyr,0.000000,0.000000,0.000000\n")
        XCTAssertEqual(w.rowsWritten, 2)
        XCTAssertTrue(w.isClosed)
    }

    func testHeaderOnlyFileIsValid() throws {
        let url = tempURL()
        let w = try CSVWriter(url: url, header: ["a", "b"])
        try w.close()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "a,b\n")
    }

    func testBufferFlushesAtThreshold() throws {
        let url = tempURL()
        let w = try CSVWriter(url: url, header: ["v"], flushThreshold: 16)
        try w.write(row: ["12345678"])
        let sizeBefore = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int
        XCTAssertEqual(sizeBefore, 2)
        try w.write(row: ["12345678"])
        let sizeAfter = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int
        XCTAssertEqual(sizeAfter, 20)
        try w.close()
    }

    func testCloseTwiceIsHarmless() throws {
        let w = try CSVWriter(url: tempURL(), header: ["a"])
        try w.close()
        XCTAssertNoThrow(try w.close())
    }
}
