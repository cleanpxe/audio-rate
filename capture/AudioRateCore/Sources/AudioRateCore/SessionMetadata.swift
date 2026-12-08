// metadata.json schema v0 — the capture section only. SessionBundle adds the
// DMP session-sheet fields in a later step. Written twice per session: once
// after validation (a blocked handset still leaves a diagnosis) and once at stop.
import Foundation

public struct AudioSummary: Codable, Equatable {
    public var file: String
    public var framesWritten: Int
    public var durationS: Double
    public var buffers: Int
    public var dropouts: Int
    public var clippedSamples: Int

    public init(file: String, framesWritten: Int, durationS: Double, buffers: Int, dropouts: Int, clippedSamples: Int) {
        self.file = file; self.framesWritten = framesWritten; self.durationS = durationS
        self.buffers = buffers; self.dropouts = dropouts; self.clippedSamples = clippedSamples
    }
}

public enum EndReason: String, Codable, Equatable {
    case user
    case interruption
    case routeChange = "route_change"
    case error
}

public struct SessionMetadata: Codable, Equatable {
    public var schemaVersion: Int = 3
    public var appVersion: String
    public var createdAt: Date
    public var bundleIdLocal: String
    public var readbacks: CaptureReadbacks
    public var faults: [CaptureFault]
    public var audioAnchor: AudioAnchor?
    public var audio: AudioSummary?
    public var imu: ImuSummary?
    public var strap: StrapSummary?
    public var session: SessionSetup?
    public var events: EventsSummary?
    public var sheet: [String: JSONValue]?
    public var preflight: [PreflightItem]?
    public var endedBy: EndReason?
    public var error: String?

    public init(appVersion: String, createdAt: Date, bundleIdLocal: String,
                readbacks: CaptureReadbacks, faults: [CaptureFault]) {
        self.appVersion = appVersion
        self.createdAt = createdAt
        self.bundleIdLocal = bundleIdLocal
        self.readbacks = readbacks
        self.faults = faults
    }

    // Explicit encode so optional sections appear as `null` rather than being omitted.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(appVersion, forKey: .appVersion)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(bundleIdLocal, forKey: .bundleIdLocal)
        try c.encode(readbacks, forKey: .readbacks)
        try c.encode(faults, forKey: .faults)
        try c.encode(audioAnchor, forKey: .audioAnchor)
        try c.encode(audio, forKey: .audio)
        try c.encode(imu, forKey: .imu)
        try c.encode(strap, forKey: .strap)
        try c.encode(session, forKey: .session)
        try c.encode(events, forKey: .events)
        try c.encode(sheet, forKey: .sheet)
        try c.encode(preflight, forKey: .preflight)
        try c.encode(endedBy, forKey: .endedBy)
        try c.encode(error, forKey: .error)
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func write(to url: URL) throws {
        try Self.encoder().encode(self).write(to: url, options: .atomic)
    }

    public static func read(from url: URL) throws -> SessionMetadata {
        try decoder().decode(SessionMetadata.self, from: Data(contentsOf: url))
    }
}
