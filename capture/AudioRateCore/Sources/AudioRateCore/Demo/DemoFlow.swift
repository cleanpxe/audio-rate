import Foundation

/// The demo app's screen rules that need no iOS: step order, the microphone decision, entry validation and the
/// numbers the screens format. The views only display what these return.
public enum DemoFlow {
    // MARK: Steps

    /// This setup's steps, in order (`SetupMode.steps`).
    public static func steps(for setup: SetupMode) -> [DemoStep] { setup.steps }

    /// The next step, or nil after the last one and for a step not in this setup.
    public static func step(after step: DemoStep, setup: SetupMode) -> DemoStep? {
        let s = steps(for: setup)
        guard let i = s.firstIndex(of: step), i + 1 < s.count else { return nil }
        return s[i + 1]
    }

    /// Where Back goes: the previous step, or the chooser from the first step.
    public enum BackTarget: Equatable { case chooser, step(DemoStep) }

    /// Back is offered on every step before the rest (on the first step it returns to the chooser), and never once
    /// recording has started (rest and everything after it).
    public static func canGoBack(from step: DemoStep, setup: SetupMode) -> Bool {
        backTarget(from: step, setup: setup) != nil
    }

    /// The target of Back, or nil where Back is not offered.
    public static func backTarget(from step: DemoStep, setup: SetupMode) -> BackTarget? {
        let s = steps(for: setup)
        guard let i = s.firstIndex(of: step), let rest = s.firstIndex(of: .rest), i < rest else { return nil }
        return i == 0 ? .chooser : .step(s[i - 1])
    }

    /// Callbacks (timers) carry the session token they started under; one from an earlier session is ignored.
    public static func acceptsCallback(from token: Int, current: Int) -> Bool { token == current }

    /// The progress bar: this step's position, 1/n at the first step and 1 at the last; 0 for a step not in this setup.
    public static func progress(at step: DemoStep, setup: SetupMode) -> Double {
        let s = steps(for: setup)
        guard let i = s.firstIndex(of: step) else { return 0 }
        return Double(i + 1) / Double(s.count)
    }

    // MARK: Background and the automatic stop

    /// The app left the screen (Home, another app, the lock button). A recording session goes on (rest, counts, Ready
    /// and workout keep recording in the background); with no session recording, a microphone check that has not
    /// started recording is discarded and the level preview stops, so nothing listens while the app is away.
    public static func discardsPreparedCheckOnBackground(recording: Bool) -> Bool { !recording }

    /// The steps between the microphone check and the rest (age, find your pulse): they go on to start recording with
    /// the check already made, so when the check was discarded in the background they return to the microphone step.
    public static func reliesOnMicCheck(_ step: DemoStep, setup: SetupMode) -> Bool {
        let s = steps(for: setup)
        guard let i = s.firstIndex(of: step), let mic = s.firstIndex(of: .microphone),
              let rest = s.firstIndex(of: .rest) else { return false }
        return i > mic && i < rest
    }

    public static let micCheckLost = "The microphone check was reset while the app was away. Check the microphone again."

    /// A session stops itself after 90 minutes of recording (Ruling R16): it now runs with the screen locked, and a
    /// forgotten one must not record a person without end. Session (audio) time since the recording started.
    public static let autoStopAfterS = 5400.0
    public static func shouldAutoStop(elapsedS: Double) -> Bool { elapsedS >= autoStopAfterS }
    public static let autoStopMessage = "Stopped automatically after 90 minutes."

    /// What ended the session, as `demo.json` records it (`ended_by`). `error` is every error stop of the shared
    /// capture (a failed write, an audio engine configuration change, a first buffer without a valid time); the
    /// capture reports them as one reason, and `metadata.json` keeps the text.
    public enum SessionEnd: String, Equatable, CaseIterable {
        case stop
        case autoStop = "auto_stop_90min"
        case interruption
        case routeChange = "route_change"
        case error
    }

    /// `autoStop`: the stop that went through was the automatic one. `capture`: the reason the shared capture gave
    /// (nil in the fake session). When the capture ended the recording itself, that is what happened, also when a
    /// stop was asked for in the same moment.
    public static func sessionEnd(autoStop: Bool, capture: EndReason?) -> SessionEnd {
        switch capture {
        case .interruption?: return .interruption
        case .routeChange?: return .routeChange
        case .error?: return .error
        case .user?, nil: return autoStop ? .autoStop : .stop
        }
    }

    /// The pulse check is taken immediately after stopping or not at all (Ruling R18): skipped when the session ended
    /// while the app was not in front, and after the automatic stop, since nobody was there to count at once.
    public static func skipsPulseCheck(endedBy: SessionEnd, endedWhileAway: Bool) -> Bool {
        endedWhileAway || endedBy == .autoStop
    }

    /// The screen after the session ended: the step after the workout (the full setup's pulse check) when a workout
    /// was started and the pulse check is not skipped, else the summary.
    public static func stepAfterEnd(setup: SetupMode, workoutStarted: Bool, endedBy: SessionEnd,
                                    endedWhileAway: Bool) -> DemoStep {
        guard workoutStarted, let next = step(after: .workout, setup: setup) else { return .summary }
        if next == .pulseCheck, skipsPulseCheck(endedBy: endedBy, endedWhileAway: endedWhileAway) { return .summary }
        return next
    }

    // MARK: Counts

    /// What the counts screen does next with the numbers entered so far.
    public enum CountsNext: Equatable {
        /// The two counts differ by more than one beat: run one more 15 s count and ask for it.
        case askThird
        /// Go on. nil when the quick setup's count was skipped: no bpm is shown.
        case done(restingHR: Double?)
        /// Show the message; Continue stays off.
        case invalid(String)
    }

    /// Counts asked after the rest: two in the full setup, one in the quick setup.
    public static func countsAsked(_ setup: SetupMode) -> Int { setup == .quick ? 1 : 2 }
    /// Only the quick setup's count can be skipped.
    public static func countCanBeSkipped(_ setup: SetupMode) -> Bool { setup == .quick }
    /// Where the +/- entry starts (17 beats in 15 s = 68 bpm). No keyboard while recording.
    public static let countStart = 17

    /// Full setup: two counts, a third when they disagree (`PulseCount.resolve`). Quick setup: one count, or none
    /// (skipped). The messages are PulseCount's.
    public static func countsResult(_ counts: [Int], setup: SetupMode) -> CountsNext {
        if counts.isEmpty, countCanBeSkipped(setup) { return .done(restingHR: nil) }
        let asked = countsAsked(setup)
        let allowed = setup == .full ? asked...(asked + 1) : asked...asked
        guard allowed.contains(counts.count) else {
            if case .invalid(let m) = PulseCount.resolve(counts), counts.count <= asked { return .invalid(m) }
            return .invalid(asked == 1 ? "Enter one count." : "Enter both counts.")
        }
        switch PulseCount.resolve(counts) {
        case .restingHR(let hr): return .done(restingHR: hr)
        case .needThird: return .askThird
        case .invalid(let m): return .invalid(m)
        }
    }

    /// The session stopped on or before the counts screen: the resting HR from whatever counts were confirmed. One
    /// valid count, two that agree, or three resolve; two that disagree with no third resolve to nothing (the raw
    /// counts are still recorded by the caller).
    public static func settleOnStop(_ counts: [Int], setup: SetupMode) -> Double? {
        guard !counts.isEmpty, case .restingHR(let hr) = PulseCount.resolve(counts) else { return nil }
        return hr
    }

    /// The heading of a 15 s count round after the rest; `index` is the number of counts already confirmed.
    public static func countRoundTitle(index: Int, setup: SetupMode) -> String {
        if countsAsked(setup) == 1, index == 0 { return "Your count" }
        switch index {
        case 0: return "First count"
        case 1: return "Second count"
        default: return "Third count"
        }
    }

    /// The line under the +/- entry once a round has ended.
    public static func tappedNote(_ tapped: Int) -> String {
        tapped == 0 ? "No taps. Set the number you counted." : "Tapped \(tapped). Adjust if you miscounted."
    }

    // MARK: Estimated bpm and the pulse check

    /// The estimated heart rate the screens show and demo.json records (one value for both): `PulseCount.bpm` at the
    /// shown whole-number %HRR, rounded. nil without a reading, a resting HR or an age.
    public static func estimatedBpm(shown: Double?, restingHR: Double?, age: Int?) -> Int? {
        guard let v = shown, v.isFinite, let rest = restingHR, let age else { return nil }
        let bpm = PulseCount.bpm(hrr: Double(DemoDisplay.percent(v)), restingHR: rest, hrMax: PulseCount.hrMax(age: age))
        return Int(bpm.rounded())
    }

    /// Lowest and highest estimated bpm over the shown readings; nil without a resting HR or any reading.
    public static func estimatedBpmRange(shown: [Double?], restingHR: Double?, age: Int?) -> (low: Int, high: Int)? {
        let bpms = shown.compactMap { estimatedBpm(shown: $0, restingHR: restingHR, age: age) }
        guard let lo = bpms.min(), let hi = bpms.max() else { return nil }
        return (lo, hi)
    }

    /// Beats in 15 s right after stopping (32-200 bpm): wider than the resting range, since the heart is still fast.
    public static let pulseCheckRange = 8...50
    public static let pulseCheckStart = 25
    public static func pulseCheckBpm(_ count: Int) -> Int { count * 4 }

    // MARK: Rating

    public static let ratingRange = 0...10

    /// The +/- buttons. Unrated (nil) goes to 0 on +, stays unrated on -; the value stays in 0...10.
    public static func stepRating(_ rating: Int?, by delta: Int) -> Int? {
        guard let r = rating else { return delta > 0 ? ratingRange.lowerBound : nil }
        return min(ratingRange.upperBound, max(ratingRange.lowerBound, r + delta))
    }

    // MARK: Traces

    /// Unbroken runs of readings (index, value), split wherever there is no reading, so a chart draws gaps.
    public static func runs(_ values: [Double?]) -> [[(index: Int, value: Double)]] {
        var out: [[(index: Int, value: Double)]] = []
        var cur: [(index: Int, value: Double)] = []
        for (i, v) in values.enumerated() {
            if let v, v.isFinite { cur.append((i, v)) }
            else if !cur.isEmpty { out.append(cur); cur = [] }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: Microphone

    /// The rates the live chain runs at. The capture app also accepts 44.1 kHz; the demo cannot measure it.
    public static let supportedSampleRates: Set<Double> = [16000, 48000]
    static let bluetoothMessage = "Bluetooth microphones are not used. Plug in wired EarPods or choose the iPhone microphone."
    static let notFoundMessage = "That microphone was not found. Plug it in, or choose the iPhone microphone."

    /// nil when the demo can record from this route at this rate; otherwise the message to show (Continue stays off).
    public static func micRefusal(sampleRate: Double, portType: String) -> String? {
        if portType.hasPrefix("Bluetooth") { return bluetoothMessage }
        if !CaptureReadbacks.allowedPortTypes.contains(portType) {
            return "This input (\(portType)) is not a built-in or wired microphone. Choose another microphone."
        }
        if !supportedSampleRates.contains(sampleRate) {
            return "This microphone runs at \(Int(sampleRate)) Hz. The demo needs 16000 or 48000 Hz. "
                + "Choose another microphone."
        }
        return nil
    }

    /// A microphone check holds only for the microphone it checked; any other choice needs a new check.
    public static func micCheckHolds(checked: SessionMicrophone?, chosen: SessionMicrophone) -> Bool { checked == chosen }

    /// A plain message for readback faults from the shared capture check.
    public static func micMessage(for faults: [CaptureFault]) -> String {
        if faults.contains(where: { $0.code == "route_port_type" && $0.message.contains("Bluetooth") }) { return bluetoothMessage }
        if faults.contains(where: { $0.code == "selected_microphone_unavailable" }) { return notFoundMessage }
        return "The microphone check failed: " + faults.map(\.message).joined(separator: "; ")
    }

    // MARK: Age

    /// The age, or the message to show. Whole years only.
    public static func parseAge(_ text: String) -> (age: Int?, message: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let age = Int(t) else { return (nil, "Enter your age in years.") }
        if let problem = PulseCount.validateAge(age) { return (nil, problem) }
        return (age, nil)
    }

    // MARK: Rest

    /// The model's own refusal rule: fewer rest windows with a breathing rate and it cannot run.
    public static let minUsableRestReadings = 5
    /// One count round lasts 15 s.
    public static let countIntervalS = 15.0
    /// Added when the person asks for one more minute of rest.
    public static let extraRestS = 60

    public static func canStartWorkout(usableRestReadings: Int) -> Bool { usableRestReadings >= minUsableRestReadings }

    public static func message(for error: DemoChainError) -> String {
        switch error {
        case .tooFewBreathingRates(let n):
            return "Only \(n) of the 5 breathing readings needed were found. Rest one more minute and breathe normally."
        case .tooFewRestWindows(let n):
            return "Only \(n) of the 5 rest readings needed were found. Rest one more minute without talking."
        case .noRestMark:
            return "The rest was not recorded. Stop and start again."
        }
    }

    static let hintAfterS = 30.0
    static let hintMinLevelDbfs = -70.0

    /// "Breathing not picked up": the meter shows sound, yet no rest reading has a breathing rate after 30 s of rest.
    public static func showBreathingHint(restElapsedS: Double, usableRestReadings: Int, levelDbfs: Double) -> Bool {
        restElapsedS >= hintAfterS && usableRestReadings == 0 && levelDbfs > hintMinLevelDbfs
    }

    /// m:ss, whole seconds rounded down; negative or NaN shows 0:00.
    public static func clock(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Time left, rounded up so the countdown shows 3:00 at the start and 0:00 only at the end.
    public static func countdown(restS: Int, elapsedS: Double) -> String {
        let left = Double(restS) - elapsedS
        return clock(left > 0 ? left.rounded(.up) : 0)
    }

    /// The summary's opening line: the zone that held the most time, with that time and the workout's length as the
    /// bars and the duration show them. A tie goes to the harder zone. nil when no window had a reading.
    public static func takeaway(secondsInZone: [Zone: Double], durationS: Double) -> String? {
        func s(_ z: Zone) -> Double { secondsInZone[z] ?? 0 }
        guard let top = Zone.allCases.max(by: { (s($0), $0.rawValue) < (s($1), $1.rawValue) }), s(top) > 0 else { return nil }
        return "Most time in \(top.name.lowercased()): \(clock(s(top))) of \(clock(durationS))"
    }

    // MARK: Live screen

    /// "42%" (DemoDisplay.percent), or "—" for no reading.
    public static func hrrText(_ hrr: Double?) -> String {
        guard let v = hrr, v.isFinite else { return "—" }
        return "\(DemoDisplay.percent(v))%"
    }

    /// What the live screen's chip and title say.
    public enum LiveStatus: Equatable {
        /// No workout reading yet (the first one takes about 10-15 s).
        case waiting
        /// Readings have begun, but this window is masked or has no breathing rate.
        case noReading
        case reading
    }

    public static func liveStatus(current: Double?, workoutReadings: Int) -> LiveStatus {
        if current != nil { return .reading }
        return workoutReadings == 0 ? .waiting : .noReading
    }

    /// No workout window was read: the summary says so instead of drawing empty charts.
    public static func stoppedBeforeWorkout(_ readings: [DemoReading]) -> Bool {
        !readings.contains { $0.phase == .workout }
    }

    /// Seconds in the current zone: the trailing run of readings in the zone of the last reading, 5 s each. A window
    /// with no reading neither counts nor ends the run.
    public static func timeInZone(_ shown: [Double?]) -> Double {
        guard let last = shown.last(where: { $0 != nil }) ?? nil else { return 0 }
        let zone = DemoDisplay.zone(last)
        var n = 0
        for v in shown.reversed() {
            guard let v else { continue }
            if DemoDisplay.zone(v) != zone { break }
            n += 1
        }
        return Double(n) * 5
    }

    // MARK: Session folders

    /// The folder that holds the session bundles (`sessions`, or `debug-fake` for the fake session) under `documents`.
    /// Creates it when missing and marks it excluded from iCloud and Finder backups every time it is resolved, since a
    /// recreated folder loses the flag.
    public static func sessionRoot(documents: URL, fake: Bool) throws -> URL {
        var root = documents.appendingPathComponent(fake ? "debug-fake" : "sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root
    }
}

/// `derived/demo_live.csv`: exactly the readings the live chain returned, as shown at the time (Ruling R7).
public enum DemoLiveLog {
    public static let fileName = "derived/demo_live.csv"

    public static func header(inputNames: [String]) -> [String] {
        ["window", "end_s", "breaths_per_min", "modulation_db", "centroid_hz", "high_band_dbfs"]
            + inputNames + ["raw_hrr", "shown_hrr", "masked"]
    }

    /// One row; a missing or non-finite value is an empty cell. Doubles use Swift's shortest round-trip form.
    public static func row(_ r: DemoReading) -> [String] {
        func cell(_ v: Double?) -> String { v.map { $0.isFinite ? "\($0)" : "" } ?? "" }
        let inputs = r.inputs.map { $0.map(cell) } ?? Array(repeating: "", count: TreeModel.inputCount)
        return [String(r.window), cell(r.endS), cell(r.hand.breathsPerMin), cell(r.hand.modulationDb),
                cell(r.hand.centroidHz), cell(r.hand.highBandDbfs)]
            + inputs + [cell(r.rawHRR), cell(r.shownHRR), r.masked ? "1" : "0"]
    }

    /// Every regular, non-hidden file under the bundle (relative paths, sorted), except the checksum list itself.
    public static func bundleFiles(_ bundle: URL) throws -> [String] {
        let base = bundle.standardizedFileURL.resolvingSymlinksInPath().path
        guard let e = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        for case let url as URL in e {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let p = url.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = p.hasPrefix(base + "/") ? String(p.dropFirst(base.count + 1)) : url.lastPathComponent
            if rel != BundlePaths.checksumsFileName { out.append(rel) }
        }
        return out.sorted()
    }
}

/// `demo.json`: what the person entered and what the app ran, beside the shared `metadata.json`.
public struct DemoRecord {
    public var setup: SetupMode
    public var age: Int?
    /// The final numbers, after any +/- adjustment; the resting HR comes from these only.
    public var counts: [Int]
    /// The tally tapped in each kept round, parallel to `counts`; a round without an entry here was not tapped (0).
    public var countsTapped: [Int] = []
    /// nil when the count was skipped: no bpm is shown.
    public var restingHR: Double?
    public var modelSHA256: String
    public var appBuild: String
    public var rating: Int?
    public var pulseCheckCount: Int?
    /// The tally tapped during the pulse check (0 when not tapped); written only with a pulse check.
    public var pulseCheckTapped = 0
    /// The last %HRR shown; the pulse check's estimated_bpm is `DemoFlow.estimatedBpm` of it, the number the screen
    /// showed.
    public var lastShownHRR: Double?
    /// The app's estimate of the audio start time minus AudioCapture's anchor, in ms (marks are stamped from the
    /// estimate); nil until the recording has stopped.
    public var anchorErrorMs: Double?
    /// What ended the session and whether the app was out of front then (R18); nil until the session has ended.
    public var endedBy: DemoFlow.SessionEnd?
    public var endedWhileAway: Bool?

    public init(setup: SetupMode, age: Int?, counts: [Int], restingHR: Double?, modelSHA256: String, appBuild: String) {
        self.setup = setup; self.age = age; self.counts = counts; self.restingHR = restingHR
        self.modelSHA256 = modelSHA256; self.appBuild = appBuild
    }

    public var hrMax: Double? { age.map(PulseCount.hrMax) }

    public func jsonData() throws -> Data {
        func orNull(_ v: Any?) -> Any { v ?? NSNull() }
        let estimated = DemoFlow.estimatedBpm(shown: lastShownHRR, restingHR: restingHR, age: age)
        let pulse: Any = pulseCheckCount.map {
            ["count": $0, "tapped": pulseCheckTapped, "estimated_bpm": orNull(estimated)] as [String: Any]
        } ?? NSNull()
        let tapped = counts.indices.map { $0 < countsTapped.count ? countsTapped[$0] : 0 }
        let obj: [String: Any] = [
            "schema": 1, "setup": setup.rawValue, "rest_s": setup.restSeconds, "age": orNull(age), "counts": counts,
            "counts_tapped": tapped,
            "resting_hr": orNull(restingHR), "hr_max": orNull(hrMax), "model_sha256": modelSHA256,
            "app_build": appBuild, "rating": orNull(rating), "pulse_check": pulse,
            "anchor_error_ms": orNull(anchorErrorMs),
            "ended_by": orNull(endedBy?.rawValue), "ended_while_away": orNull(endedWhileAway),
        ]
        return try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
    }
}
