// Bundle integrity (test 9) and Ray's dashboard handoff manifest (audiorate-handoff-1).
import CryptoKit
import Foundation

public enum Checksums {
    public static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Writes `checksums.sha256` ("<hex>  <name>" per line, like sha256sum) and returns its text.
    public static func writeList(bundle: URL, files: [String]) throws -> String {
        var text = ""
        for name in files { text += try sha256Hex(of: bundle.appendingPathComponent(name)) + "  " + name + "\n" }
        try Data(text.utf8).write(to: bundle.appendingPathComponent(BundlePaths.checksumsFileName), options: .atomic)
        return text
    }
}

public struct HandoffManifest: Codable, Equatable {
    public struct FileEntry: Codable, Equatable {
        public var path: String
        public var sizeBytes: Int
        public var sha256: String
    }
    public var schemaVersion = "audiorate-handoff-1"
    public var complete = true
    public var sessionId: String
    public var audioFile: String
    public var completedUtc: String
    public var files: [FileEntry]

    /// Every regular, non-hidden file in the bundle except ready.json itself, sorted by name.
    public static func build(bundle: URL, sessionId: String, audioFile: String, now: Date = Date()) throws -> HandoffManifest {
        let names = try FileManager.default.contentsOfDirectory(atPath: bundle.path)
            .filter { !$0.hasPrefix(".") && $0 != BundlePaths.readyFileName }
            .sorted()
        var entries: [FileEntry] = []
        for name in names {
            let url = bundle.appendingPathComponent(name)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard (attrs[.type] as? FileAttributeType) == .typeRegular else { continue }
            entries.append(FileEntry(path: name, sizeBytes: (attrs[.size] as? NSNumber)?.intValue ?? 0, sha256: try Checksums.sha256Hex(of: url)))
        }
        let f = ISO8601DateFormatter()
        return HandoffManifest(sessionId: sessionId, audioFile: audioFile, completedUtc: f.string(from: now), files: entries)
    }

    /// Written last, via a temp file + rename, so a watcher never sees a partial manifest.
    public func write(to bundle: URL) throws {
        let data = try SessionMetadata.encoder().encode(self)
        let tmp = bundle.appendingPathComponent(".ready-\(UUID().uuidString).part")
        try data.write(to: tmp)
        let dest = bundle.appendingPathComponent(BundlePaths.readyFileName)
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: tmp, to: dest)
    }
}
