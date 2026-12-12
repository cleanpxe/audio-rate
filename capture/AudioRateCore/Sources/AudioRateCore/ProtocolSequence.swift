// The Lab Session Runbook §3 order as data, so the recording screen's one "Next" button
// cannot skip or misspell a transition. Stages repeat until endStages(); RPE is available
// in stages and in the drift bout.
import Foundation

public struct ProtocolSequence: Equatable {
    private static let preStages = ["rest_start", "ref_start", "sync_start", "practice_start", "warmup_start"]   // knock/clap come from the sync card
    private static let postStages = ["bout_start", "recovery2_start", "session_end"]
    public static let freeLabels = ["knock", "clap", "speech", "note", "aborted", "pulse_count", "rest_end"]

    private var preIndex = 0
    public private(set) var stageCount = 0
    private var stagesDone = false
    private var postIndex = 0
    private var boutRpeCount = 0

    public init() {}

    public var inStages: Bool { stageCount > 0 && !stagesDone }
    public var inBout: Bool { stagesDone && postIndex == 1 }
    public var rpeAvailable: Bool { inStages || inBout }
    public var canEndStages: Bool { inStages }
    public var isEnded: Bool { stagesDone && postIndex >= Self.postStages.count }

    public var nextLabel: String? {
        if preIndex < Self.preStages.count { return Self.preStages[preIndex] }
        if !stagesDone { return "stage_\(stageCount + 1)_start" }
        if postIndex < Self.postStages.count { return Self.postStages[postIndex] }
        return nil
    }

    public mutating func next() -> String? {
        guard let label = nextLabel else { return nil }
        if preIndex < Self.preStages.count { preIndex += 1 }
        else if !stagesDone { stageCount += 1 }
        else { postIndex += 1 }
        return label
    }

    /// Forward jumps available from here (Skip to… and End session). Backward jumps don't exist: Undo is the way back.
    public static let skippable = ["recovery1_start", "bout_start", "recovery2_start", "session_end"]
    private static let skipRank = ["recovery1_start": 6, "bout_start": 7, "recovery2_start": 8, "session_end": 9]
    private static let postIndexAfter = ["recovery1_start": 0, "bout_start": 1, "recovery2_start": 2, "session_end": 3]

    /// Rank of the last step reached: pre-stage steps 0–4, stages 5, recovery 1 = 6, bout 7, recovery 2 = 8, end 9.
    private var currentRank: Int {
        if !stagesDone { return stageCount > 0 ? 5 : preIndex - 1 }
        return 6 + postIndex
    }

    public var skipTargets: [String] { Self.skippable.filter { Self.skipRank[$0]! > currentRank } }

    /// Jump forward to `label` (it is emitted as the mark). nil for a backward or unknown target.
    public mutating func skip(to label: String) -> String? {
        guard let rank = Self.skipRank[label], rank > currentRank, let post = Self.postIndexAfter[label] else { return nil }
        preIndex = Self.preStages.count
        stagesDone = true
        postIndex = post
        boutRpeCount = 0
        return label
    }

    public mutating func endStages() -> String? {
        guard canEndStages else { return nil }
        stagesDone = true
        return "recovery1_start"
    }

    public mutating func rpe() -> String? {
        if inStages { return "rpe_\(stageCount)" }
        if inBout { boutRpeCount += 1; return "rpe_bout_\(boutRpeCount)" }
        return nil
    }

    private static let knownRe = try! NSRegularExpression(
        pattern: #"^(recording_start|rest_start|ref_start|sync_start|undo|knock|clap|practice_start|warmup_start|stage_\d+_start|rpe_\d+|recovery1_start|bout_start|rpe_bout_\d+|recovery2_start|session_end|speech|note|aborted|pulse_count|rest_end)$"#)
    public static func isKnown(_ label: String) -> Bool {
        knownRe.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
    }
}
