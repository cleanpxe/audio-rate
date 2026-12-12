import XCTest
@testable import AudioRateCore

final class TreeModelTests: XCTestCase {
    private struct Case: Decodable { let x: [Double?]; let y: Double }
    private struct Cases: Decodable { let cases: [Case] }

    private func fixtureURL() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "tree_synthetic", withExtension: "json", subdirectory: "Fixtures"))
    }

    func testMatchesPythonOnFixture() throws {
        let url = try fixtureURL()
        let model = try TreeModel.load(from: url)
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url)).cases
        XCTAssertEqual(cases.count, 50)
        XCTAssertTrue(cases.contains { $0.x.contains { $0 == nil } })
        for c in cases {
            let x = c.x.map { $0 ?? Double.nan }
            XCTAssertEqual(model.predict(x), c.y, accuracy: 1e-9)
        }
    }

    func testHashMatchesPython() throws {
        // Printed by `tree_json.file_sha256` for the committed fixture file.
        XCTAssertEqual(try TreeModel.load(from: fixtureURL()).sha256,
                       "f68f3602c065f0fb4e4f58d6777a71f89ae5165fcca427c2a4de2defe51bf767")
    }

    func testRejectsWrongInputCount() throws {
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL())) as? [String: Any])
        obj["inputs"] = Array((obj["inputs"] as! [String]).dropLast())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tree-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        XCTAssertThrowsError(try TreeModel.load(from: url)) { XCTAssertEqual($0 as? TreeModelError, .wrongInputCount) }
    }

    func testRejectsBadSchema() throws {
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL())) as? [String: Any])
        obj["schema"] = 2
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tree-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        XCTAssertThrowsError(try TreeModel.load(from: url)) { XCTAssertEqual($0 as? TreeModelError, .badSchema) }
        XCTAssertThrowsError(try TreeModel.load(from: url.appendingPathExtension("missing")))
    }

    func testPredictWithWrongLengthIsNaN() throws {
        XCTAssertTrue(try TreeModel.load(from: fixtureURL()).predict([1, 2, 3]).isNaN)
    }

    func testFrozenParity() throws {
        let env = ProcessInfo.processInfo.environment
        guard let modelPath = env["AUDIORATE_MODEL_JSON"], let csvPath = env["AUDIORATE_PARITY_INPUTS"] else {
            throw XCTSkip("AUDIORATE_MODEL_JSON / AUDIORATE_PARITY_INPUTS not set")
        }
        let model = try TreeModel.load(from: URL(fileURLWithPath: modelPath))
        let text = try String(contentsOfFile: csvPath, encoding: .utf8)
        var rows = 0, worst = 0.0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).dropFirst() {
            let cells = line.split(separator: ",", omittingEmptySubsequences: false)
            XCTAssertEqual(cells.count, 15)
            let v = cells.map { $0.isEmpty ? Double.nan : Double($0)! }
            let diff = abs(model.predict(Array(v[0..<14])) - v[14])
            worst = max(worst, diff); rows += 1
        }
        print("FROZEN PARITY rows \(rows) max abs diff \(worst)")
        XCTAssertEqual(rows, 4110)
        XCTAssertLessThanOrEqual(worst, 1e-9)
    }
}
