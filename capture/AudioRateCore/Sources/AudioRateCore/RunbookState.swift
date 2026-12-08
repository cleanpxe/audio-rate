// The recording screen's model: the runbook sequence, the effective marks (after undo), per-step
// timers and RPE due times, and the timeline. Pure and Mac-tested; the app only renders it.
import Foundation

public struct ProtocolStep: Equatable {
    public enum Kind: Equatable { case timed, sync, end }
    public let label: String
    public let title: String
    public let instruction: String
    public let plannedS: Double?
    public let rpeFirstDueS: Double?   // seconds into the step when the first RPE falls due
    public let rpeEveryS: Double?      // repeat interval (drift bout); nil = one RPE per step
    public let kind: Kind

    public static func info(for label: String) -> ProtocolStep? {
        func step(_ title: String, _ instr: String, _ planned: Double?, rpeFirst: Double? = nil, rpeEvery: Double? = nil, kind: Kind = .timed) -> ProtocolStep {
            ProtocolStep(label: label, title: title, instruction: instr, plannedS: planned, rpeFirstDueS: rpeFirst, rpeEveryS: rpeEvery, kind: kind)
        }
        switch label {
        case "rest_start": return step("Seated rest", "Sit still, no talking. Resting HR is the last 3 min.", 300)
        case "ref_start": return step("Reference playback", "Play eval/reference.wav through the external speaker (never the MacBook speakers) at the taped distance, then hold. Nobody moves near the phone.", 66)
        case "sync_start": return step("Sync impulses", "Knock the phone's back once, holding it. Then clap one hand while the other touches the electrodes.", nil, kind: .sync)
        case "practice_start": return step("Practice ride", "Light load. Explain Borg 6–20 and the three ratings; take one practice rating.", 180)
        case "warmup_start": return step("Warm-up", "Fixed low wattage.", 180)
        case "recovery1_start": return step("Recovery 1", "Unloaded pedalling or seated. Keep recording.", 240)
        case "bout_start": return step("Drift bout", "Constant moderate load. RPE every 5 min and at the end.", 900, rpeFirst: 300, rpeEvery: 300)
        case "recovery2_start": return step("Recovery 2", "Unloaded pedalling or seated. Keep recording.", 240)
        case "session_end": return step("End", "Stop the recording, then disconnect the strap.", nil, kind: .end)
        default:
            if let n = stageNumber(label) {
                return step("Stage \(n)", "Wattage step \(n). Borg overall, legs and breathing in the last 30 s.", 210, rpeFirst: 180)
            }
            return nil
        }
    }

    static func stageNumber(_ label: String) -> Int? {
        guard label.hasPrefix("stage_"), label.hasSuffix("_start") else { return nil }
        return Int(label.dropFirst(6).dropLast(6))
    }
}

public struct RunbookMark: Equatable {
    public let label: String
    public let tNs: UInt64
    public let note: String?
}

public struct TimelineItem: Equatable {
    public enum State: Equatable { case done, now, upcoming }
    public let title: String
    public let state: State
    public let detail: String?
}

public struct RunbookState: Equatable {
    public private(set) var sequence = ProtocolSequence()
    public private(set) var marks: [RunbookMark] = []      // effective marks, oldest first
    private var before: [ProtocolSequence] = []              // the sequence before each effective mark

    public init() {}

    private mutating func push(_ label: String, _ t: UInt64, _ note: String?, snapshot: ProtocolSequence) -> RunbookMark {
        let m = RunbookMark(label: label, tNs: t, note: note)
        marks.append(m); before.append(snapshot)
        return m
    }

    @discardableResult public mutating func next(at t: UInt64) -> RunbookMark? {
        let snap = sequence
        guard let l = sequence.next() else { return nil }
        return push(l, t, nil, snapshot: snap)
    }

    @discardableResult public mutating func endStages(at t: UInt64) -> RunbookMark? {
        let snap = sequence
        guard let l = sequence.endStages() else { return nil }
        return push(l, t, nil, snapshot: snap)
    }

    @discardableResult public mutating func skip(to label: String, at t: UInt64) -> RunbookMark? {
        let snap = sequence
        guard let l = sequence.skip(to: label) else { return nil }
        return push(l, t, nil, snapshot: snap)
    }

    public var skipTargets: [String] { sequence.skipTargets }

    @discardableResult public mutating func rpe(at t: UInt64) -> RunbookMark? {
        let snap = sequence
        guard let l = sequence.rpe() else { return nil }
        return push(l, t, nil, snapshot: snap)
    }

    @discardableResult public mutating func free(_ label: String, note: String?, at t: UInt64) -> RunbookMark {
        push(label, t, note, snapshot: sequence)
    }

    /// Removes the latest effective mark and restores the sequence to before it. Chains.
    @discardableResult public mutating func undo() -> RunbookMark? {
        guard let m = marks.popLast(), let snap = before.popLast() else { return nil }
        sequence = snap
        return m
    }

    public var undoLabel: String? { marks.last?.label }

    public var currentStepMark: RunbookMark? { marks.last { ProtocolStep.info(for: $0.label) != nil } }
    public var currentStep: ProtocolStep? { currentStepMark.flatMap { ProtocolStep.info(for: $0.label) } }
    public var nextTitle: String? { sequence.nextLabel.flatMap { ProtocolStep.info(for: $0)?.title } }

    public func elapsedInStep(now: UInt64) -> Double? {
        guard let m = currentStepMark, now >= m.tNs else { return nil }
        return Double(now - m.tNs) / 1e9
    }

    private func marksInCurrentStep() -> [RunbookMark] {
        guard let m = currentStepMark, let i = marks.lastIndex(of: m) else { return [] }
        return Array(marks[(i + 1)...])
    }

    /// Seconds until the next RPE is due in the current step (negative = overdue); nil when none is due.
    public func rpeDueIn(now: UInt64) -> Double? {
        guard let step = currentStep, let first = step.rpeFirstDueS, let elapsed = elapsedInStep(now: now) else { return nil }
        let taken = marksInCurrentStep().filter { $0.label.hasPrefix("rpe_") }.count
        if let every = step.rpeEveryS { return first + Double(taken) * every - elapsed }
        return taken > 0 ? nil : first - elapsed
    }

    public var syncStatus: (knock: Bool, clap: Bool) {
        guard let i = marks.lastIndex(where: { $0.label == "sync_start" }) else { return (false, false) }
        let after = marks[(i + 1)...]
        return (after.contains { $0.label == "knock" }, after.contains { $0.label == "clap" })
    }

    static func mmss(_ s: Double) -> String { let t = Int(s.rounded()); return String(format: "%d:%02d", t / 60, t % 60) }

    public func timeline() -> [TimelineItem] {
        var items: [TimelineItem] = []
        let steps = marks.enumerated().filter { ProtocolStep.info(for: $0.element.label) != nil }
        for (k, (idx, m)) in steps.enumerated() {
            let info = ProtocolStep.info(for: m.label)!
            let isCurrent = k == steps.count - 1
            let endIdx = isCurrent ? marks.count : steps[k + 1].offset
            let inside = marks[(idx + 1)..<endIdx]
            var extras: [String] = []
            if info.kind == .sync {
                extras.append("knock " + (inside.contains { $0.label == "knock" } ? "✓" : "–") + " clap " + (inside.contains { $0.label == "clap" } ? "✓" : "–"))
            }
            if info.rpeFirstDueS != nil {
                let n = inside.filter { $0.label.hasPrefix("rpe_") }.count
                if n > 0 { extras.append(n == 1 ? "RPE ✓" : "RPE ×\(n)") }
            }
            if isCurrent {
                items.append(TimelineItem(title: info.title, state: .now, detail: extras.isEmpty ? nil : extras.joined(separator: " · ")))
            } else {
                let dur = Self.mmss(Double(steps[k + 1].element.tNs - m.tNs) / 1e9)
                items.append(TimelineItem(title: info.title, state: .done, detail: ([dur] + extras).joined(separator: " · ")))
            }
        }
        var sim = sequence
        while let l = sim.nextLabel {
            if ProtocolStep.stageNumber(l) != nil {
                if sim.inStages { items.append(TimelineItem(title: "Stage \(sim.stageCount + 1) · or finish the stages", state: .upcoming, detail: nil)) }
                else { items.append(TimelineItem(title: "Stages · 3–4 × 3:30", state: .upcoming, detail: nil)); _ = sim.next() }
                _ = sim.endStages()
                items.append(TimelineItem(title: "Recovery 1", state: .upcoming, detail: nil))
            } else {
                items.append(TimelineItem(title: ProtocolStep.info(for: l)?.title ?? l, state: .upcoming, detail: nil))
                _ = sim.next()
            }
        }
        return items
    }
}
