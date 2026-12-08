// When iOS posts a route-change notification mid-recording, stop only if the INPUT actually changed.
// The 09-29 11:01 run was lost to reason 4 ("override") at the moment recording started; a notice that
// leaves the same allowed microphone in place is logged as a note and the recording continues.
import Foundation

public enum RouteChangePolicy {
    public static func shouldStop(originalPort: String, newPort: String?) -> Bool {
        guard let new = newPort else { return true }                          // no input at all
        return new != originalPort || !CaptureReadbacks.allowedPortTypes.contains(new)
    }

    /// AVAudioSession.RouteChangeReason raw values, spelled out for logs.
    public static func reasonName(_ raw: Int) -> String {
        switch raw {
        case 0: return "unknown"
        case 1: return "new device available"
        case 2: return "old device unavailable"
        case 3: return "category change"
        case 4: return "override"
        case 5: return "wake from sleep"
        case 6: return "no suitable route for category"
        case 7: return "route configuration change"
        default: return "reason \(raw)"
        }
    }
}
