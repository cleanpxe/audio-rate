import Foundation

public enum CaptureError: Error, Equatable, CustomStringConvertible {
    case permissionDenied
    case sessionConfigFailed(String)
    case readbacksFailed([CaptureFault])
    case engineStartFailed(String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .permissionDenied: return "microphone permission denied"
        case .sessionConfigFailed(let why): return "session configuration failed: \(why)"
        case .readbacksFailed(let faults): return "readbacks failed: " + faults.map(\.message).joined(separator: "; ")
        case .engineStartFailed(let why): return "audio engine failed to start: \(why)"
        case .writeFailed(let why): return "write failed: \(why)"
        }
    }
}
