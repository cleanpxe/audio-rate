// What the demo's Live Activity (lock screen and Dynamic Island) shows: the state the app sends, how it is derived
// from a reading, when it is sent again, and the words each presentation uses. Pure: no ActivityKit here, so the
// package still builds and tests on macOS. The app's DemoLiveActivity sends the state; the widget extension draws
// `IslandMapping.face`.
import Foundation

extension Zone: Codable {}

extension Zone {
    /// The zone's own name; "Near max" where space is short (the live trace's gutter, the Dynamic Island).
    public var shortName: String { self == .nearMaximal ? "Near max" : name }
}

/// The Live Activity's content state. Small on purpose: it is serialized on every update.
public struct IslandState: Codable, Hashable {
    public enum Phase: String, Codable {
        /// The timed seated rest.
        case rest
        /// After the rest, before *Start workout* (the counts and Ready screens).
        case ready
        /// The workout, before any workout reading has existed.
        case waiting
        case workout
    }

    public var phase: Phase
    /// nil unless a current reading exists.
    public var zone: Zone?
    /// `DemoDisplay.percent` of the current reading.
    public var percent: Int?
    public var likelyHarder: Bool
    /// Rest phase: when the countdown reaches zero.
    public var restEnds: Date?
    /// Workout phase: for the elapsed timer text.
    public var workoutStarted: Date?
    public var quickSetup: Bool

    public init(phase: Phase, zone: Zone?, percent: Int?, likelyHarder: Bool, restEnds: Date?, workoutStarted: Date?,
                quickSetup: Bool) {
        self.phase = phase; self.zone = zone; self.percent = percent; self.likelyHarder = likelyHarder
        self.restEnds = restEnds; self.workoutStarted = workoutStarted; self.quickSetup = quickSetup
    }
}

/// The words and values of one presentation of the activity, for a state and whether the system calls it stale.
public struct IslandFace: Equatable {
    public enum Clock: Equatable {
        case none
        /// The rest countdown (system timer text).
        case countdown(to: Date)
        /// The workout's elapsed time (system timer text).
        case elapsed(since: Date)
    }

    /// The ceiling marker, worded and drawn as on the app's live screen. A presentation with no room for the whole
    /// sentence leaves the marker out; it is never shortened.
    public static let harderText = "Likely harder than shown"
    public static let harderSymbol = "exclamationmark.triangle.fill"

    /// The headline: the zone's name, or what is going on.
    public var title: String
    /// The same in a word or two, for the expanded island's leading corner.
    public var short: String
    /// The same in one short word, for the compact view beside the camera ("No reading" does not fit there).
    public var compact: String
    /// "52%" or "—"; nil where the presentation has no number (rest, ready).
    public var value: String?
    /// "52" or "—" for the minimal view; nil where there is no number.
    public var number: String?
    /// The current reading's zone (the dot's colour, the lit segment); nil without one.
    public var zone: Zone?
    public var clock: Clock
    public var likelyHarder: Bool
    public var quickSetup: Bool
    /// A current estimate is shown: the "estimate from breathing" line applies.
    public var isEstimate: Bool

    /// Under or beside the number on the lock screen: what the number is. nil when no number is shown.
    public var caption: String? { isEstimate ? "of reserve · estimate" : nil }
    /// The expanded island's body line. The number itself is drawn once, above it.
    public var detail: String { isEstimate ? "of heart-rate reserve" : title }
    /// The expanded island's last line: the caveats that apply; nil when none does.
    public var footnote: String? {
        let parts = [isEstimate ? "Estimate from breathing" : nil, quickSetup ? "Quick setup" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// The ceiling marker's text when it applies (a current number at or above 55), else nil.
    public var harder: String? { likelyHarder && isEstimate ? Self.harderText : nil }
}

public enum IslandMapping {
    /// Every update carries a stale date this far ahead; past it the activity shows no number.
    public static let staleAfterS = 20.0
    /// An unchanged state is sent again after this long, so the stale date keeps moving while the app is alive.
    public static let resendAfterS = 10.0
    /// Two updates are at least this far apart unless the phase changed.
    public static let minGapS = 1.0

    /// The state for the session's phase and latest reading. Zone, percent and the ceiling flag derive from the shown
    /// whole number exactly as on the live screen (`DemoDisplay.current` → `percent` → `Zone`). `.workout` (or
    /// `.waiting`) with no current reading is `.waiting` until a workout window has existed, `.workout` after
    /// (`hasHadReading`: the session's workout history is not empty, whether or not its windows gave a number, as
    /// in `DemoFlow.liveStatus`). Rest and ready never carry a number; each date is kept only in its own phase.
    public static func state(phase: IslandState.Phase, latest: DemoReading?, hasHadReading: Bool,
                             restEnds: Date?, workoutStarted: Date?, quickSetup: Bool) -> IslandState {
        switch phase {
        case .rest:
            return IslandState(phase: .rest, zone: nil, percent: nil, likelyHarder: false, restEnds: restEnds,
                               workoutStarted: nil, quickSetup: quickSetup)
        case .ready:
            return IslandState(phase: .ready, zone: nil, percent: nil, likelyHarder: false, restEnds: nil,
                               workoutStarted: nil, quickSetup: quickSetup)
        case .waiting, .workout:
            guard let shown = latest.flatMap(DemoDisplay.current) else {
                return IslandState(phase: hasHadReading ? .workout : .waiting, zone: nil, percent: nil,
                                   likelyHarder: false, restEnds: nil, workoutStarted: workoutStarted,
                                   quickSetup: quickSetup)
            }
            return IslandState(phase: .workout, zone: DemoDisplay.zone(shown), percent: DemoDisplay.percent(shown),
                               likelyHarder: DemoDisplay.likelyHarderShown(shown), restEnds: nil,
                               workoutStarted: workoutStarted, quickSetup: quickSetup)
        }
    }

    /// The first state and a new phase go out at once. Otherwise never within `minGapS` of the last update (a fast
    /// run of readings, as with the debug `-demoSpeed`, must not flood the system); after that, a changed state goes
    /// out, and an unchanged one when the last update is `resendAfterS` old.
    public static func shouldSend(_ new: IslandState, last: IslandState?, sinceLastS: Double) -> Bool {
        guard let last else { return true }
        if new.phase != last.phase { return true }
        if sinceLastS < minGapS { return false }
        return new != last || sinceLastS >= resendAfterS
    }

    /// What a presentation says. A stale activity shows no number, no zone and no clock in any phase: an old number
    /// must never look current.
    public static func face(_ s: IslandState, stale: Bool) -> IslandFace {
        if stale {
            return IslandFace(title: "No recent reading", short: "No recent", compact: "Stale", value: "—",
                              number: "—", zone: nil, clock: .none, likelyHarder: false, quickSetup: s.quickSetup,
                              isEstimate: false)
        }
        switch s.phase {
        case .rest:
            return IslandFace(title: "Sit still and breathe", short: "Rest", compact: "Rest", value: nil, number: nil,
                              zone: nil, clock: s.restEnds.map { .countdown(to: $0) } ?? .none, likelyHarder: false,
                              quickSetup: s.quickSetup, isEstimate: false)
        case .ready:
            return IslandFace(title: "Ready when you are", short: "Ready", compact: "Ready", value: nil, number: nil,
                              zone: nil, clock: .none, likelyHarder: false, quickSetup: s.quickSetup,
                              isEstimate: false)
        case .waiting, .workout:
            let clock: IslandFace.Clock = s.workoutStarted.map { .elapsed(since: $0) } ?? .none
            guard let zone = s.zone, let percent = s.percent else {
                let waiting = s.phase == .waiting
                return IslandFace(title: waiting ? "Waiting for the first reading" : "No reading",
                                  short: waiting ? "Waiting" : "No reading", compact: waiting ? "Waiting" : "No data",
                                  value: "—", number: "—", zone: nil, clock: clock, likelyHarder: false,
                                  quickSetup: s.quickSetup, isEstimate: false)
            }
            return IslandFace(title: zone.name, short: zone.shortName, compact: zone.shortName, value: "\(percent)%",
                              number: "\(percent)", zone: zone, clock: clock, likelyHarder: s.likelyHarder,
                              quickSetup: s.quickSetup, isEstimate: true)
        }
    }
}
