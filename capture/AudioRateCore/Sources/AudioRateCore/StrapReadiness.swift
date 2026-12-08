// What the strap panel says while the Polar SDK brings features up, and what it says when the SDK gives up.
// The app needs three features (hr · online streaming · device time setup). In SDK 8.3.0 those reduce to
// "HR notifications enabled" and "PSFTP notifications enabled". The H10 serves HR to two centrals but its
// Polar services to one, so a second phone with the app open connects and then never gets the rest
// (Ray's phone, 2026-10-11). The SDK reports that through bleSdkFeaturesReadiness; this turns it into words.
// Feature names are the SDK enum cases as strings so this module stays free of the Polar dependency.
import Foundation

public enum StrapReadiness {
    /// SDK feature name → short label, in the order the panel shows them.
    public static let needed: [(name: String, label: String)] = [
        ("feature_hr", "hr"),
        ("feature_polar_online_streaming", "streaming"),
        ("feature_polar_device_time_setup", "time"),
    ]
    public static let likelyCause = "another phone or app is probably holding the strap; close the other capture app, Polar Flow / Beat and any trainer app, then Seek again"

    private static func ticks(_ ready: Set<String>) -> String {
        needed.map { "\($0.label) \(ready.contains($0.name) ? "✓" : "–")" }.joined(separator: ", ")
    }

    /// Panel text while connected and waiting.
    public static func waitingText(ready: Set<String>) -> String {
        "waiting for features: " + ticks(ready)
    }

    /// nil when every needed feature is ready; otherwise the failure line for `State.failed`.
    public static func failureText(ready: [String], unavailable: [String]) -> String? {
        let readySet = Set(ready), unavailableSet = Set(unavailable)
        let missing = needed.filter { !readySet.contains($0.name) && !unavailableSet.contains($0.name) }.map(\.label)
        let gone = needed.filter { unavailableSet.contains($0.name) }.map(\.label)
        if missing.isEmpty && gone.isEmpty { return nil }
        var text = "features not ready: " + missing.joined(separator: ", ")
        if !gone.isEmpty { text += (missing.isEmpty ? "" : ";") + " unavailable on this device: " + gone.joined(separator: ", ") }
        let have = needed.filter { readySet.contains($0.name) }.map { "\($0.label) ✓" }
        if !have.isEmpty { text += " (" + have.joined(separator: ", ") + ")" }
        return text + " — " + likelyCause
    }
}
