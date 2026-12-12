// The screen flow: the setup chooser, then the setup's steps (AudioRateCore SetupMode.steps; full = welcome, consent,
// microphone, age, find your pulse, rest, counts, ready, workout, pulse check, summary; quick drops welcome, find
// your pulse and the pulse check). Step order, Back, entry validation and formatting come from DemoFlow; this file
// only moves between screens and calls the session. Kept between sessions: the age and the coach-mark flag, nothing
// else.
import Combine
import Foundation
import UIKit
import AudioRateCore

@MainActor
final class FlowModel: ObservableObject {
    enum Screen: Equatable { case chooser, step(DemoStep) }

    static let lastAgeKey = "demo.lastAge"

    @Published private(set) var screen: Screen = .chooser
    @Published private(set) var session: DemoSession
    @Published private(set) var setup: SetupMode = .full

    // Microphone
    @Published var micChoice: SessionMicrophone = .earPods
    @Published private(set) var checkedMic: SessionMicrophone?
    @Published private(set) var micMessage: String?
    @Published private(set) var micChecking = false
    @Published private(set) var micLevel: Double?
    @Published private(set) var previewNote: String?
    let pretest = MicPretest()   // level preview before the check; in memory only, never written

    // Age
    @Published var ageText = ""
    @Published private(set) var ageMessage: String?
    /// Recording could not start (shown on the step before the rest: age or find your pulse).
    @Published private(set) var startMessage: String?

    // Rest and ready
    @Published private(set) var restTargetS = 0
    @Published private(set) var restS: Double = 0
    @Published private(set) var flowMessage: String?

    // Counts (after the rest, recording still running): one 15 s round at a time, tapped or counted silently, then
    // set with +/- (never the keyboard).
    enum RoundPhase { case intro, running, done }
    /// Counts confirmed so far (the final, adjusted numbers).
    @Published private(set) var counts: [Int] = []
    /// The tally tapped in each confirmed round, parallel to `counts`.
    @Published private(set) var countsTapped: [Int] = []
    @Published private(set) var roundPhase: RoundPhase = .intro
    /// Changes for every round and every "Count again", so the round's view starts fresh.
    @Published private(set) var roundID = 0
    /// "Count again": the new round starts without the start button.
    @Published private(set) var roundAutoStart = false
    /// The current round's tally, once it has ended.
    @Published private(set) var roundTapped = 0
    /// The count being entered.
    @Published private(set) var countValue = DemoFlow.countStart
    /// The two counts disagree: a third round follows.
    @Published private(set) var needsThird = false
    @Published private(set) var countsMessage: String?
    /// The counts are settled (a resting HR, or skipped); "one more minute" of rest then returns to Ready.
    private var countsSettled = false

    // Pulse check (full setup, after the stop) and summary
    @Published private(set) var pulseCheckValue = DemoFlow.pulseCheckStart
    @Published private(set) var pulseCheckTimerDone = false
    /// The tally tapped during the pulse check (saved with it).
    @Published private(set) var pulseCheckTapped = 0
    /// Saved when the person continues from the pulse check; nil when skipped.
    @Published private(set) var pulseCheck: Int?
    @Published private(set) var rating: Int?
    @Published private(set) var finishMessage: String?

    /// Changes with every new session; timers started under an older token are ignored (DemoFlow.acceptsCallback).
    @Published private(set) var sessionToken = 0

    private var timer: Timer?
    private var stateWatch: AnyCancellable?
    /// The app is (or was, until `returned`) in the background.
    private var away = false
    /// Counts the trips to the background, so a microphone check that was running across one is not kept.
    private var awayCount = 0
    /// A passed microphone check was discarded in the background: the microphone step says so and asks again.
    private var checkLost = false
    private var fakeLevelPhase = 0.0
    /// The session's Live Activity (lock screen and Dynamic Island), and the two wall-clock dates its timer texts use.
    private let island = DemoLiveActivity()
    private var restEndsAt: Date?
    private var workoutStartedAt: Date?

    init() {
        session = DemoSession()
        watch()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    var modelMissing: Bool {
        if case .modelMissing = session.state { return true }
        return false
    }

    var canContinueFromMic: Bool {
        if case .ready = session.state { return DemoFlow.micCheckHolds(checked: checkedMic, chosen: micChoice) && !micChecking }
        return false
    }

    /// "Breathing not picked up": sound on the meter but no usable rest reading after 30 s.
    var showBreathingHint: Bool {
        session.workoutStartS == nil && DemoFlow.showBreathingHint(restElapsedS: restS,
                                                                    usableRestReadings: session.usableRestReadings,
                                                                    levelDbfs: Double(session.levelDbfs))
    }

    var canStartWorkout: Bool { DemoFlow.canStartWorkout(usableRestReadings: session.usableRestReadings) }

    // MARK: Actions

    func choose(_ mode: SetupMode) {
        setup = mode
        session.setup = mode
        if session.usesSyntheticReadings {
            ageText = "30"
        } else {
            ageText = mode == .quick ? (UserDefaults.standard.object(forKey: Self.lastAgeKey) as? Int).map(String.init) ?? "" : ""
        }
        guard let first = DemoFlow.steps(for: mode).first else { return }
        screen = .step(first)
    }

    var currentStep: DemoStep? {
        if case .step(let s) = screen { return s }
        return nil
    }

    func canGoBack(from step: DemoStep) -> Bool { DemoFlow.canGoBack(from: step, setup: setup) }

    /// Back, before recording only (DemoFlow.backTarget). The first step returns to the chooser (nothing recorded or
    /// prepared yet). Returning to the microphone screen asks for a fresh check.
    func goBack() {
        guard let step = currentStep, let target = DemoFlow.backTarget(from: step, setup: setup) else { return }
        if step == .microphone { pretest.stop() }
        ageMessage = nil
        startMessage = nil
        switch target {
        case .chooser: newSession()
        case .step(let prev): screen = .step(prev)
        }
    }

    func continueFromWelcome() { advance(from: .welcome) }
    func continueFromFindPulse() { advance(from: .findPulse) }

    func agree() async {
        _ = await session.requestPermission()   // a refusal is reported by the microphone check
        advance(from: .consent)
    }

    /// Entering the microphone screen (also by Back) starts the level preview, which reconfigures the audio session;
    /// a check made before that no longer holds, so it is discarded and Continue needs a fresh check.
    func micAppeared() {
        checkedMic = nil
        micMessage = checkLost ? DemoFlow.micCheckLost : nil
        checkLost = false
        session.discardPrepared()
        startPreview()
    }

    /// A different microphone invalidates the check: Continue needs a fresh check (and a fresh prepare).
    func micChanged() {
        micMessage = nil
        if !DemoFlow.micCheckHolds(checked: checkedMic, chosen: micChoice) {
            checkedMic = nil
            session.discardPrepared()
        }
        startPreview()
    }

    func checkMic() async {
        pretest.stop()
        micChecking = true
        micMessage = nil
        checkedMic = nil
        let choice = micChoice, trips = awayCount
        do {
            try await session.prepare(microphone: choice)
            if trips == awayCount {
                checkedMic = choice
            } else {
                // The app left the screen during the check: nothing stays prepared while it is away.
                session.discardPrepared()
                micMessage = DemoFlow.micCheckLost
            }
        } catch {
            micMessage = "\(error)"
        }
        micChecking = false
    }

    func continueFromMic() {
        guard canContinueFromMic else { return }
        pretest.stop()
        advance(from: .microphone)
    }

    /// The warning goes as soon as the value changes.
    func ageEdited() { ageMessage = nil }

    func continueFromAge() {
        let parsed = DemoFlow.parseAge(ageText)
        ageMessage = parsed.message
        guard let age = parsed.age else { return }
        session.age = age
        if !session.usesSyntheticReadings { UserDefaults.standard.set(age, forKey: Self.lastAgeKey) }
        advance(from: .age)
    }

    // MARK: Counts

    /// Which count is being entered: 0, 1 (full) and 2 (the third).
    var countIndex: Int { counts.count }

    func stepCount(by delta: Int) {
        countValue = min(PulseCount.countRange.upperBound, max(PulseCount.countRange.lowerBound, countValue + delta))
        countsMessage = nil
    }

    /// A round's 15 s starts (also "Count again"): marked pulse_count, after rest_end, so the offline scorer can look.
    /// CountTimer calls this when the tap button is on screen (one main-queue turn after), not at the Start press, so
    /// [pulse_count, +15 s] is the interval the taps fall in (R17).
    func countRoundStarted() {
        session.markPulseCount()
        roundPhase = .running
    }

    /// The round ended by itself: the +/- entry starts at the tally when it is a plausible count, else at 17.
    func countRoundTimed(token: Int, tally: TapTally) {
        guard DemoFlow.acceptsCallback(from: token, current: sessionToken), roundPhase == .running else { return }
        roundTapped = tally.count
        countValue = tally.preset(in: PulseCount.countRange, fallback: DemoFlow.countStart)
        countsMessage = nil
        roundPhase = .done
    }

    /// Runs this round again at once, discarding its tally.
    func countAgain() {
        guard roundPhase == .done else { return }
        nextRound(autoStart: true)
    }

    func continueCounts() {
        guard roundPhase == .done else { return }
        let entered = counts + [countValue], tapped = countsTapped + [roundTapped]
        if entered.count < DemoFlow.countsAsked(setup) {
            counts = entered; countsTapped = tapped
            nextRound(autoStart: false)
            return
        }
        switch DemoFlow.countsResult(entered, setup: setup) {
        case .invalid(let m):
            countsMessage = m
        case .askThird:
            counts = entered; countsTapped = tapped
            needsThird = true
            nextRound(autoStart: false)
        case .done(let hr):
            counts = entered; countsTapped = tapped
            settleCounts(restingHR: hr)
        }
    }

    func skipCount() {
        guard DemoFlow.countCanBeSkipped(setup), roundPhase == .intro,
              case .done(let hr) = DemoFlow.countsResult([], setup: setup) else { return }
        counts = []; countsTapped = []
        settleCounts(restingHR: hr)
    }

    private func nextRound(autoStart: Bool) {
        roundID += 1
        roundAutoStart = autoStart
        roundTapped = 0
        countValue = DemoFlow.countStart
        countsMessage = nil
        roundPhase = autoStart ? .running : .intro
    }

    private func settleCounts(restingHR: Double?) {
        countsMessage = nil
        session.counts = counts
        session.countsTapped = countsTapped
        session.restingHR = restingHR
        countsSettled = true
        advance(from: .counts)
    }

    // MARK: Pulse check and summary

    var estimatedBpmNow: Int? {
        DemoFlow.estimatedBpm(shown: session.lastShown, restingHR: session.restingHR, age: session.age)
    }

    func stepPulseCheck(by delta: Int) {
        let r = DemoFlow.pulseCheckRange
        pulseCheckValue = min(r.upperBound, max(r.lowerBound, pulseCheckValue + delta))
    }

    /// The +/- entry starts at the tally when it lies in the pulse-check range, else at 25.
    func pulseCheckTimed(token: Int, tally: TapTally) {
        guard DemoFlow.acceptsCallback(from: token, current: sessionToken) else { return }
        pulseCheckTapped = tally.count
        pulseCheckValue = tally.preset(in: DemoFlow.pulseCheckRange, fallback: DemoFlow.pulseCheckStart)
        pulseCheckTimerDone = true
    }

    /// Saved to demo.json at once, so a kill on the summary keeps it; Done writes it again with the rating.
    func savePulseCheck() {
        pulseCheck = pulseCheckValue
        do { try session.finish(rating: nil, pulseCheck: pulseCheck, pulseCheckTapped: pulseCheckTapped) } catch {
            finishMessage = "The pulse check could not be saved: \(error)"
        }
        advance(from: .pulseCheck)
    }

    func skipPulseCheck() {
        pulseCheck = nil
        advance(from: .pulseCheck)
    }

    func stepRating(by delta: Int) { rating = DemoFlow.stepRating(rating, by: delta) }

    /// Writes the rating and the pulse check into demo.json (and the checksums again), then back to the chooser.
    func done() {
        do {
            try session.finish(rating: rating, pulseCheck: pulseCheck, pulseCheckTapped: pulseCheckTapped)
        } catch {
            finishMessage = "The rating could not be saved: \(error)"
            return
        }
        newSession()
    }

    // MARK: Rest and workout

    func oneMoreMinute() {
        restTargetS = max(restTargetS, Int(restS.rounded(.up))) + DemoFlow.extraRestS
        restEndsAt = Date().addingTimeInterval((Double(restTargetS) - restS) / DebugOptions.speed)
        session.restExtended()
        flowMessage = nil
        screen = .step(.rest)
    }

    func startWorkout() {
        do {
            try session.startWorkout()
            workoutStartedAt = Date()
            flowMessage = nil
            screen = .step(.workout)
        } catch let e as DemoChainError {
            flowMessage = DemoFlow.message(for: e)
        } catch {
            flowMessage = "\(error)"
        }
    }

    func stop() { session.stop() }

    /// The app left the screen (Home, another app, the lock button). A recording session goes on: the audio, the
    /// chain, the marks and this model's 0.2 s tick all keep running in the background (the target's `audio` background
    /// mode), so the rest still ends on time and the screens are current on return. With no session recording, the
    /// level preview stops and a microphone check that has not started recording is discarded, so nothing listens
    /// while the app is away.
    func backgrounded() {
        away = true
        awayCount += 1
        syncIsland(force: true)                  // what the lock screen shows is current as the app leaves
        guard DemoFlow.discardsPreparedCheckOnBackground(recording: session.isRecording) else { return }
        pretest.stop()
        guard session.hasPreparedCheck else { return }
        session.discardPrepared()
        checkedMic = nil
        checkLost = true
    }

    /// Back in front. Recording: refresh the countdown now rather than at the next tick. Not recording: the
    /// microphone step gets its level preview back, and a check discarded while away is asked for again, from the
    /// microphone step (the steps after it cannot start recording without one).
    func returned() {
        guard away else { return }
        away = false
        if session.isRecording { tick(); return }
        guard let step = currentStep else { checkLost = false; return }
        if step == .microphone {
            if checkLost { micMessage = DemoFlow.micCheckLost }
            checkLost = false
            // A check still running owns the audio session; it reports "check again" itself when it returns.
            if !micChecking { startPreview() }
        } else if checkLost, DemoFlow.reliesOnMicCheck(step, setup: setup) {
            ageMessage = nil
            startMessage = nil
            screen = .step(.microphone)          // micAppeared shows the message and starts the preview
        } else {
            checkLost = false
        }
    }

    func newSession() {
        pretest.stop()
        session.discardPrepared()   // a check that never started recording; keeps a finished bundle
        session = DemoSession()
        sessionToken += 1
        watch()
        checkedMic = nil; micMessage = nil; ageMessage = nil; flowMessage = nil; startMessage = nil
        checkLost = false
        restTargetS = 0; restS = 0
        counts = []; countsTapped = []; roundPhase = .intro; roundID += 1; roundAutoStart = false; roundTapped = 0
        countValue = DemoFlow.countStart; needsThird = false; countsMessage = nil; countsSettled = false
        pulseCheckValue = DemoFlow.pulseCheckStart; pulseCheckTimerDone = false; pulseCheckTapped = 0; pulseCheck = nil
        rating = nil; finishMessage = nil
        screen = .chooser
    }

    // MARK: Internals

    private func advance(from step: DemoStep) {
        guard let next = DemoFlow.step(after: step, setup: setup) else { return }
        if next == .rest {
            do {
                try session.beginRest()
            } catch {
                startMessage = "\(error)"
                return
            }
            startMessage = nil
            restTargetS = setup.restSeconds
            restEndsAt = Date().addingTimeInterval(Double(restTargetS) / DebugOptions.speed)
            workoutStartedAt = nil
            screen = .step(next)
            if let state = islandState() { island.start(startedAt: Date(), state: state) }
            return
        }
        screen = .step(next)
    }

    /// What the Live Activity shows now; nil when no session is recording. The rest phase lasts while the rest screen
    /// is up; the counts and Ready screens are "ready".
    private func islandState() -> IslandState? {
        guard session.isRecording else { return nil }
        let phase: IslandState.Phase = session.workoutStartS != nil ? .workout : (screen == .step(.rest) ? .rest : .ready)
        return IslandMapping.state(phase: phase, latest: session.latest, hasHadReading: !session.shownHistory.isEmpty,
                                   restEnds: restEndsAt, workoutStarted: workoutStartedAt, quickSetup: setup == .quick)
    }

    /// From the 0.2 s tick, so within 0.2 s of a phase change. The controller sends a new phase at once, a changed
    /// reading at least 1 s after the last update, and an unchanged state every 10 s.
    private func syncIsland(force: Bool = false) {
        guard let state = islandState() else { return }
        island.update(state, force: force)
    }

    /// Stopped on or before the counts screen: keep the counts already confirmed, resolve what can be resolved, and
    /// write demo.json again with them.
    private func keepCountsOnStop() {
        guard !countsSettled, !counts.isEmpty else { return }
        session.counts = counts
        session.countsTapped = countsTapped
        session.restingHR = DemoFlow.settleOnStop(counts, setup: setup)
        countsSettled = true
        do { try session.finish(rating: nil, pulseCheck: nil, pulseCheckTapped: 0) } catch {
            finishMessage = "The counts could not be saved: \(error)"
        }
    }

    private func startPreview() {
        pretest.stop()
        micLevel = nil
        previewNote = nil
        guard !session.isFake else { return }
        pretest.start(expectedInput: micChoice == .earPods ? .wired : nil)
    }

    /// When the session ends: the pulse check (full setup, after a workout, ended by a stop with the app in front:
    /// DemoFlow.stepAfterEnd, R18) or straight to the summary.
    private func watch() {
        stateWatch = session.$state.sink { [weak self] s in
            guard case .ended = s else { return }
            // The session's single end path publishes this: the Live Activity ends now, not a turn later.
            MainActor.assumeIsolated { self?.island.end() }
            // Published before the value lands; read it on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pretest.stop()
                    self.keepCountsOnStop()
                    let s = self.session
                    self.screen = .step(DemoFlow.stepAfterEnd(setup: self.setup, workoutStarted: s.workoutStartS != nil,
                                                              endedBy: s.endedBy ?? .stop,
                                                              endedWhileAway: s.endedWhileAway))
                }
            }
        }
    }

    private func tick() {
        defer { syncIsland() }
        if screen == .step(.microphone) {
            if session.isFake {
                fakeLevelPhase += 0.2 * 2 * .pi / 4
                micLevel = -40 + 10 * sin(fakeLevelPhase)
            } else {
                micLevel = pretest.liveStats?.peakDbfs
                if case .failed(let why) = pretest.phase { previewNote = "Level preview unavailable: \(why)" }
            }
        }
        guard session.isRecording, session.workoutStartS == nil else { return }
        restS = session.countdownRestS
        if screen == .step(.rest), restS >= Double(restTargetS) {
            session.markRestEnd()                  // the rest reference ends with the timed rest, not at Start workout
            // The counts are taken once, after the first full rest; "one more minute" returns to Ready.
            screen = .step(countsSettled ? .ready : (DemoFlow.step(after: .rest, setup: setup) ?? .ready))
        }
    }
}
