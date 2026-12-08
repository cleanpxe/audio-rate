// Session-bundle folder naming (DMP §1). Codes are TEST or Pxx — never a name.
import Foundation

public enum BundlePaths {
    public static let audioFileName = "audio_A.wav"
    public static let metadataFileName = "metadata.json"
    public static let imuFileName = "imu_A.csv"
    public static let rrFileName = "h10_rr.csv"
    public static let ecgFileName = "h10_ecg.csv"
    public static let accFileName = "h10_acc.csv"
    public static let eventsFileName = "events.csv"
    public static let checksumsFileName = "checksums.sha256"
    public static let readyFileName = "ready.json"
    public static func audioFileName(role: PhoneRole) -> String { "audio_\(role.rawValue).wav" }
    public static func imuFileName(role: PhoneRole) -> String { "imu_\(role.rawValue).csv" }

    private static let codePattern = try! NSRegularExpression(pattern: #"^(TEST|P\d\d)$"#)
    private static let folderPattern = try! NSRegularExpression(pattern: #"^(TEST|P\d\d)_\d{4}-\d{2}-\d{2}(_\d{6})?$"#)

    public static func isValidCode(_ code: String) -> Bool {
        codePattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
    }

    public static func isValidFolderName(_ name: String) -> Bool {
        folderPattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    public static func folderName(code: String, date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        return "\(code)_\(f.string(from: date))"
    }

    public enum PathError: Error, Equatable { case invalidCode(String) }

    /// Creates `<root>/<code>_<date>_<time>/` and returns its URL.
    public static func createBundle(root: URL, code: String, date: Date) throws -> URL {
        guard isValidCode(code) else { throw PathError.invalidCode(code) }
        let url = root.appendingPathComponent(folderName(code: code, date: date), isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
