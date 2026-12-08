// events.csv — every button press on the host clock. Labels are validated against the
// runbook vocabulary so a typo cannot enter a bundle.
import Foundation

public struct EventsSummary: Codable, Equatable {
    public var file: String
    public var count: Int
    public var firstLabel: String?
    public var lastLabel: String?
    public var aborted: Bool
    public init(file: String, count: Int, firstLabel: String?, lastLabel: String?, aborted: Bool) {
        self.file = file; self.count = count; self.firstLabel = firstLabel; self.lastLabel = lastLabel; self.aborted = aborted
    }
}

public enum EventLogError: Error, Equatable { case unknownLabel(String) }

public final class EventLogger {
    private let writer: CSVWriter
    public private(set) var count = 0
    private var first: String?
    private var last: String?
    private var aborted = false

    public init(url: URL) throws {
        writer = try CSVWriter(url: url, header: ["host_time_ns", "label", "note"], flushThreshold: 0)  // marks are rare and precious: flush each
    }

    public func mark(_ label: String, note: String? = nil, atHostNs: UInt64 = HostClock.nowNanoseconds()) throws {
        guard ProtocolSequence.isKnown(label) else { throw EventLogError.unknownLabel(label) }
        try writer.write(row: [String(atHostNs), label, Self.csvField(note ?? "")])
        count += 1
        if first == nil { first = label }
        last = label
        if label == "aborted" { aborted = true }
    }

    public func close() throws -> EventsSummary {
        try writer.close()
        return EventsSummary(file: BundlePaths.eventsFileName, count: count, firstLabel: first, lastLabel: last, aborted: aborted)
    }

    static func csvField(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") { return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return s
    }
}
