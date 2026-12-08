// The home screen's list of bundles still on the phone, read from each folder's metadata.json
// (lenient across schemas 0–3). Deletion is confined to valid bundle folders inside the root.
import Foundation

public struct BundleSummary: Equatable, Identifiable {
    public enum Status: String, Equatable { case complete, incomplete, blocked, empty }
    public var id: String { folder }
    public let folder: String
    public let url: URL
    public let status: Status
    public let participantCode: String
    public let createdAt: Date?
    public let durationS: Double?
    public let events: Int?
    public let aborted: Bool
    public let hasStrap: Bool
    public let sizeBytes: Int64
}

public enum BundleIndex {
    public enum IndexError: Error, Equatable { case notABundle(String), outsideRoot(String) }

    /// Bundle folders under `root`, newest first (by the date/time in the folder name).
    public static func scan(root: URL) -> [BundleSummary] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return names
            .filter { BundlePaths.isValidFolderName($0) }
            .map { summary(of: root.appendingPathComponent($0)) }
            .sorted { stamp($0.folder) == stamp($1.folder) ? $0.folder > $1.folder : stamp($0.folder) > stamp($1.folder) }
    }

    private static func stamp(_ folder: String) -> String {
        guard let i = folder.firstIndex(of: "_") else { return folder }
        return String(folder[folder.index(after: i)...])
    }

    private static func files(in url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    private static func metadata(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent(BundlePaths.metadataFileName)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func summary(of url: URL) -> BundleSummary {
        let folder = url.lastPathComponent
        let names = files(in: url)
        let md = metadata(url)
        let faults = (md?["faults"] as? [Any]) ?? []
        let audio = md?["audio"] as? [String: Any]
        let events = md?["events"] as? [String: Any]
        let session = md?["session"] as? [String: Any]
        let status: BundleSummary.Status
        if names.contains(BundlePaths.readyFileName) { status = .complete }
        else if !faults.isEmpty { status = .blocked }
        else if audio != nil { status = .incomplete }
        else { status = .empty }
        let code = (session?["participant_code"] as? String) ?? String(folder.prefix { $0 != "_" })
        let created = (md?["created_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        var size: Int64 = 0
        for n in names {
            size += ((try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(n).path)[.size]) as? NSNumber)?.int64Value ?? 0
        }
        return BundleSummary(folder: folder, url: url, status: status, participantCode: code, createdAt: created,
                             durationS: (audio?["duration_s"] as? NSNumber)?.doubleValue,
                             events: (events?["count"] as? NSNumber)?.intValue,
                             aborted: (events?["aborted"] as? Bool) ?? false,
                             hasStrap: md?["strap"] is [String: Any], sizeBytes: size)
    }

    /// A folder created by the checks but never recorded into: only a fault-free metadata.json.
    public static func isUnusedPrepared(_ url: URL) -> Bool {
        guard files(in: url) == [BundlePaths.metadataFileName], let md = metadata(url) else { return false }
        return ((md["faults"] as? [Any]) ?? []).isEmpty && !(md["audio"] is [String: Any])
    }

    public static func delete(_ url: URL, root: URL) throws {
        guard BundlePaths.isValidFolderName(url.lastPathComponent) else { throw IndexError.notABundle(url.lastPathComponent) }
        guard url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
                == root.standardizedFileURL.resolvingSymlinksInPath().path else { throw IndexError.outsideRoot(url.path) }
        try FileManager.default.removeItem(at: url)
    }
}

/// What still stands between the configure sheet and Record.
public enum RecordReadiness {
    public static func missing(sessionValid: Bool, strapDone: Bool, checksRan: Bool, preflight: [PreflightItem]) -> [String] {
        var out: [String] = []
        if !sessionValid { out.append("session") }
        if !strapDone { out.append("strap") }
        if !out.isEmpty { return out }
        if !checksRan { return ["checks"] }
        var ticks = 0
        for item in preflight where item.state == .fail {
            switch item.id {
            case "readbacks": out.append("readbacks")
            case "strap": out.append("strap contact")
            case "bluetooth", "reference": ticks += 1
            default: out.append(item.id)
            }
        }
        if ticks > 0 { out.append(ticks == 1 ? "1 tick" : "\(ticks) ticks") }
        return out
    }

    public static func label(_ missing: [String]) -> String {
        missing.isEmpty ? "Record" : "Record · " + missing.joined(separator: ", ") + " to go"
    }
}
