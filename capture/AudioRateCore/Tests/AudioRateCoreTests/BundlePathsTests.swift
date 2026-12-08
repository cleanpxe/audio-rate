import XCTest
@testable import AudioRateCore

final class BundlePathsTests: XCTestCase {
    func testFolderNameFormat() {
        var comps = DateComponents(); comps.year = 2026; comps.month = 9; comps.day = 23
        comps.hour = 14; comps.minute = 15; comps.second = 2
        let tz = TimeZone(identifier: "America/Chicago")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let date = cal.date(from: comps)!
        XCTAssertEqual(BundlePaths.folderName(code: "TEST", date: date, timeZone: tz), "TEST_2026-09-23_141502")
    }

    func testValidFolderNames() {
        XCTAssertTrue(BundlePaths.isValidFolderName("TEST_2026-09-23_141502"))
        XCTAssertTrue(BundlePaths.isValidFolderName("P01_2026-10-02"))
        XCTAssertFalse(BundlePaths.isValidFolderName("josh_2026-10-02"))
        XCTAssertFalse(BundlePaths.isValidFolderName("P1_2026-10-02"))
    }

    func testCreateBundleMakesDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bundles-\(UUID().uuidString)")
        let url = try BundlePaths.createBundle(root: root, code: "TEST", date: Date())
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        XCTAssertTrue(BundlePaths.isValidFolderName(url.lastPathComponent))
    }

    func testCreateBundleRejectsBadCode() {
        let root = FileManager.default.temporaryDirectory
        XCTAssertThrowsError(try BundlePaths.createBundle(root: root, code: "Alex", date: Date()))
    }
}
