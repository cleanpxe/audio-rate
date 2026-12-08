import Foundation
import AudioRateCore

/// Owns the runbook state and the events.csv logger. Every mark is stamped at the moment of the call.
/// Undo appends an `undo` event naming the undone label; events.csv stays append-only.
final class EventMarks {
    private(set) var runbook = RunbookState()
    private var logger: EventLogger?
    var count: Int { logger?.count ?? 0 }

    func open(bundleURL: URL) throws {
        runbook = RunbookState()
        logger = try EventLogger(url: bundleURL.appendingPathComponent(BundlePaths.eventsFileName))
    }

    /// Marks outside the runbook (recording_start): logged, not undoable.
    func markRaw(_ label: String, note: String? = nil) throws { try logger?.mark(label, note: note) }

    private func log(_ m: RunbookMark?) throws -> RunbookMark? {
        if let m { try logger?.mark(m.label, note: m.note, atHostNs: m.tNs) }
        return m
    }

    @discardableResult func next() throws -> RunbookMark? { try log(runbook.next(at: HostClock.nowNanoseconds())) }
    @discardableResult func endStages() throws -> RunbookMark? { try log(runbook.endStages(at: HostClock.nowNanoseconds())) }
    @discardableResult func skip(to label: String) throws -> RunbookMark? { try log(runbook.skip(to: label, at: HostClock.nowNanoseconds())) }
    @discardableResult func rpe() throws -> RunbookMark? { try log(runbook.rpe(at: HostClock.nowNanoseconds())) }
    @discardableResult func free(_ label: String, note: String? = nil) throws -> RunbookMark? {
        try log(runbook.free(label, note: note, at: HostClock.nowNanoseconds()))
    }
    @discardableResult func undo() throws -> RunbookMark? {
        guard let m = runbook.undo() else { return nil }
        try logger?.mark("undo", note: m.label)
        return m
    }

    func close() throws -> EventsSummary? { defer { logger = nil }; return try logger?.close() }
}
