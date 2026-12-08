// Closes a bundle: checksums.sha256 for every file, then ready.json last (Ray's dashboard imports on it).
import Foundation
import AudioRateCore

enum SessionBundle {
    static func finalise(bundleURL: URL, sessionId: String, audioFile: String) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: bundleURL.path)
            .filter { !$0.hasPrefix(".") && $0 != BundlePaths.readyFileName && $0 != BundlePaths.checksumsFileName }
            .sorted()
        _ = try Checksums.writeList(bundle: bundleURL, files: names)
        try HandoffManifest.build(bundle: bundleURL, sessionId: sessionId, audioFile: audioFile).write(to: bundleURL)
    }
}
