// Minimal CSV writer: header at open, rows buffered and flushed at a byte
// threshold and on close. Callers format numbers; no quoting is needed for the
// numeric/enum columns this project writes.
import Foundation

public final class CSVWriter {
    public let url: URL
    public private(set) var rowsWritten = 0
    public private(set) var isClosed = false
    private let handle: FileHandle
    private var buffer = Data()
    private let flushThreshold: Int

    public init(url: URL, header: [String], flushThreshold: Int = 65_536) throws {
        self.url = url
        self.flushThreshold = flushThreshold
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data((header.joined(separator: ",") + "\n").utf8))
    }

    public func write(row: [String]) throws {
        precondition(!isClosed, "write after close")
        buffer.append(contentsOf: Array((row.joined(separator: ",") + "\n").utf8))
        rowsWritten += 1
        if buffer.count >= flushThreshold { try flush() }
    }

    public func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    public func close() throws {
        guard !isClosed else { return }
        isClosed = true
        try flush()
        try handle.close()
    }
}
