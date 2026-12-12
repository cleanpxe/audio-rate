// One demo session: the shared AudioCapture records the bundle exactly as the capture app does, and copies of the tap
// buffers feed the FR1201R chain (AudioRateCore DemoChain) on one serial utility queue (Ruling R9, ChainEngine.swift).
// The chain never runs on the tap thread or on main; results hop back to main for the screens. A window whose
// measurement fails comes back with no reading and the recording goes on; the chain itself does not throw, so
// ChainEngine's catch path does not run today. Files: the shared metadata.json and audio_A.wav, events.csv,
// derived/demo_live.csv (each reading as it was shown), demo.json and checksums.sha256.
import AVFoundation
import Foundation
import UIKit
import AudioRateCore

enum DemoSessionError: Error, CustomStringConvertible {
    case permissionDenied
    case refused(String)
    case notPrepared

    var description: String {
        switch self {
        case .permissionDenied: return "Microphone access is off. Turn it on in Settings › AudioRate Demo, then try again."
        case .refused(let why): return why
        case .notPrepared: return "Check the microphone first."
        }
    }
}

/// Launch arguments for testing (DEBUG builds only; a release build ignores them).
enum DebugOptions {
    #if DEBUG
    /// `-demoFake 1`: no microphone; synthetic readings drive the same screens.
    static var fake: Bool { UserDefaults.standard.bool(forKey: "demoFake") }
    /// `-demoFakeNoBreath 1`: the fake session finds no breathing rate, so Start workout stays disabled.
    static var fakeNoBreath: Bool { UserDefaults.standard.bool(forKey: "demoFakeNoBreath") }
    /// `-demoSpeed N`: countdowns, the 15 s count timers and the fake session run N times faster.
    static var speed: Double {
        let v = UserDefaults.standard.double(forKey: "demoSpeed")
        return v > 0 ? v : 1
    }
    /// `-demoResetTips 1`: the live screen's coach marks show again (clears the stored flag at launch).
    static var resetTips: Bool { UserDefaults.standard.bool(forKey: "demoResetTips") }
    /// `-demoFake 1 -demoReplay PATH -demoReplayRestEndS S -demoReplayWorkoutS S`: the real chain fed from a recorded
    /// session's WAV (ReplayEngine.swift).
    static var replay: (url: URL, restEndS: Double, workoutS: Double)? {
        guard let p = UserDefaults.standard.string(forKey: "demoReplay") else { return nil }
        return (URL(fileURLWithPath: p), UserDefaults.standard.double(forKey: "demoReplayRestEndS"),
                UserDefaults.standard.double(forKey: "demoReplayWorkoutS"))
    }
    #else
    static let fake = false
    static let fakeNoBreath = false
    static let speed = 1.0
    static let resetTips = false
    #endif
}

@MainActor
final class DemoSession: ObservableObject {
    enum State { case idle, modelMissing, ready, resting, working, ended(DemoSummary) }

    @Published private(set) var state: State = .idle
    @Published private(set) var latest: DemoReading?
    @Published private(set) var levelDbfs: Float = -120
    @Published private(set) var usableRestReadings = 0
    /// Audio time since recording start (fake time in the fake session).
    @Published private(set) var elapsedS: Double = 0
    @Published private(set) var restStartS: Double?
    @Published private(set) var workoutStartS: Double?
    /// `DemoDisplay.current` of each workout reading, oldest first; nil = no reading.
    @Published private(set) var shownHistory: [Double?] = []
    /// The microphone the check accepted, e.g. "iPhone microphone · 48000 Hz".
    @Published private(set) var micDescription: String?
    /// Why the session ended, when it was not the person's stop (and any file problem).
    @Published private(set) var endNote: String?
    @Published private(set) var bundleName: String?
    /// Every reading of the session, as the chain logged them; set when the session ends (for the summary).
    @Published private(set) var readings: [DemoReading] = []
    /// The last %HRR shown in the workout (for the pulse check's estimated bpm).
    @Published private(set) var lastShown: Double?
    /// The session stopped itself after 90 minutes of recording (DemoFlow.shouldAutoStop); the summary says so.
    /// Set at the end, and only when that stop is what ended the recording (`endedBy`).
    @Published private(set) var autoStopped = false
    /// What ended the session, and whether the app was not active at that moment (R18); set when the session ends,
    /// written to demo.json, and used to decide whether the pulse check is still offered.
    @Published private(set) var endedBy: DemoFlow.SessionEnd?
    @Published private(set) var endedWhileAway = false

    var setup: SetupMode = .full                                   // fixes the rest length and the chain's rest reference
    var age: Int?
    var counts: [Int] = []
    /// The tally tapped in each kept count round, parallel to `counts`.
    var countsTapped: [Int] = []
    var restingHR: Double?                                         // nil when the count was skipped: no bpm is shown

    let isFake: Bool
    var usesSyntheticReadings: Bool {
        #if DEBUG
        isFake && DebugOptions.replay == nil
        #else
        false
        #endif
    }

    private let model: TreeModel?
    private let audio = AudioCapture()
    private var engine: ReadingEngine?
    private var events: EventLogger?
    private var bundleURL: URL?
    private var sampleRate = 0
    private var recording = false
    /// Set when the stop begins: no mark, workout start or second session_end is written after it.
    private var stopping = false
    private var filesClosed = false
    private var stopNote: String?
    /// Host time of the stop; session_end is written with it after every mark still waiting (so it is the last row).
    private var stopNs: UInt64?
    /// The stop that passed its guard was the automatic one.
    private var autoStopRequested = false
    /// Whether the app was not active when the stop was asked for (nil when the capture ended the session itself).
    private var awayAtStop: Bool?
    private var anchorErrorMs: Double?
    /// Marks handed to the chain whose events.csv row waits for the chain's time stamp, by id.
    private var unwritten: [Int: (label: String, note: String?)] = [:]
    private var nextMarkID = 0
    /// Background time for the end path: the session can end while the app is away (automatic stop, a call, EarPods
    /// unplugged), and iOS may suspend the app once the audio has stopped, before the files are closed.
    private var endTask = UIBackgroundTaskIdentifier.invalid
    private var endWatch: [NSObjectProtocol] = []

    init(fake: Bool = DebugOptions.fake) {
        isFake = fake
        if let url = Bundle.main.url(forResource: "fr1201r", withExtension: "json"),
           let m = try? TreeModel.load(from: url) {
            model = m
        } else {
            model = nil
            if !fake { state = .modelMissing }
        }
    }

    /// Seconds of rest for the countdown (DEBUG: scaled by `-demoSpeed` on the real path; fake time is already fast).
    var countdownRestS: Double {
        guard let r = restStartS else { return 0 }
        return (elapsedS - r) * (isFake ? 1 : DebugOptions.speed)
    }

    var workoutElapsedS: Double { workoutStartS.map { elapsedS - $0 } ?? 0 }

    var isRecording: Bool { recording }

    /// A microphone check has passed and recording has not started.
    var hasPreparedCheck: Bool {
        if case .ready = state { return true }
        return false
    }

    // MARK: Microphone

    func requestPermission() async -> Bool {
        isFake ? true : await audio.requestPermission()
    }

    /// Readbacks through the shared capture check, then the demo's own rule (DemoFlow.micRefusal): refuses a Bluetooth
    /// route or a rate the chain cannot run. On success the bundle exists and holds metadata.json.
    func prepare(microphone: SessionMicrophone) async throws {
        if case .modelMissing = state { throw DemoSessionError.refused("Model file missing.") }
        discardPrepared()
        if isFake {
            try await Task.sleep(nanoseconds: 300_000_000)
            let url = try BundlePaths.createBundle(root: try Self.root(fake: true), code: "TEST", date: Date())
            bundleURL = url
            sampleRate = 48000
            #if DEBUG
            if let r = DebugOptions.replay {
                guard let model else { discardPrepared(); throw DemoSessionError.refused("Model file missing.") }
                do {
                    engine = try ReplayEngine(url: r.url, model: model, restS: Double(setup.restSeconds),
                                              restEndS: r.restEndS, workoutS: r.workoutS, speed: DebugOptions.speed)
                } catch {
                    discardPrepared()
                    throw DemoSessionError.refused("The replay file could not be opened: \(error)")
                }
                micDescription = "Replayed recording (debug build) · 48000 Hz"
                state = .ready
                return
            }
            #endif
            engine = makeFakeEngine()
            micDescription = "Simulated microphone (debug build) · 48000 Hz"
            state = .ready
            return
        }
        guard await audio.requestPermission() else { throw DemoSessionError.permissionDenied }
        guard let model else { throw DemoSessionError.refused("Model file missing.") }
        let url = try BundlePaths.createBundle(root: try Self.root(fake: false), code: "TEST", date: Date())
        bundleURL = url
        let readbacks: CaptureReadbacks
        do {
            readbacks = try audio.prepare(bundleURL: url, forceWrongMode: false, microphone: microphone)
        } catch let e as CaptureError {
            discardPrepared()
            if case .readbacksFailed(let faults) = e { throw DemoSessionError.refused(DemoFlow.micMessage(for: faults)) }
            throw DemoSessionError.refused("The microphone check failed: \(e.description)")
        }
        if let why = DemoFlow.micRefusal(sampleRate: readbacks.sessionSampleRate, portType: readbacks.routePortType) {
            discardPrepared()
            throw DemoSessionError.refused(why)
        }
        sampleRate = Int(readbacks.sessionSampleRate)
        let chainEngine = ChainEngine()
        let rate = sampleRate, restS = Double(setup.restSeconds)
        do {
            try chainEngine.queue.sync { try chainEngine.configure(DemoChain(sampleRate: rate, model: model, restReferenceS: restS)) }
        } catch {
            discardPrepared()
            throw DemoSessionError.refused("The model could not start at \(rate) Hz: \(error)")
        }
        engine = chainEngine
        micDescription = "\(readbacks.routePortName) · \(rate) Hz"
        state = .ready
    }

    /// Forgets a microphone check that has not started recording: removes its bundle, back to `.idle`. A different
    /// microphone choice calls this, so Continue needs a fresh check.
    /// A successful check leaves the audio session active; this turns it off again.
    func discardPrepared() {
        guard !recording, !filesClosed else { return }
        if let url = bundleURL {
            try? FileManager.default.removeItem(at: url)
            if !isFake { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
        bundleURL = nil
        engine = nil
        micDescription = nil
        if case .ready = state { state = .idle }
    }

    // MARK: Rest and workout

    /// Starts recording and marks rest_start.
    func beginRest() throws {
        guard case .ready = state, let bundleURL, let engine else { throw DemoSessionError.notPrepared }
        let events = try EventLogger(url: bundleURL.appendingPathComponent(BundlePaths.eventsFileName))
        let names = model?.inputs ?? (1...TreeModel.inputCount).map { "input_\($0)" }
        try FileManager.default.createDirectory(at: bundleURL.appendingPathComponent("derived"), withIntermediateDirectories: true)
        try engine.queue.sync { try engine.openLog(bundleURL.appendingPathComponent(DemoLiveLog.fileName), inputNames: names) }
        engine.onUpdate = Self.updateHandler(self)
        if let chainEngine = engine as? ChainEngine {
            Self.wire(audio, to: self, engine: chainEngine)
            watchForEnd()
            do { try audio.start() } catch {
                unwatchEnd()
                _ = try? events.close()
                throw DemoSessionError.refused("Recording could not start: \(error)")
            }
        }
        self.events = events
        recording = true
        stopping = false
        filesClosed = false
        UIApplication.shared.isIdleTimerDisabled = true
        try? events.mark("recording_start")
        engine.queue.async { engine.begin() }
        mark("rest_start")
        restStartS = elapsedS
        state = .resting
    }

    /// A count round's 15 s starts (after rest_end). Masks nothing.
    func markPulseCount() { mark("pulse_count") }
    /// The timed rest countdown reached zero: the rest reference ends here (DemoChain, score_bundle).
    func markRestEnd() { mark("rest_end") }
    /// "Rest one more minute": a timed rest runs again until the next `markRestEnd()`. On the chain's queue, after any
    /// mark already handed to it.
    func restExtended() {
        guard recording, !stopping, let engine else { return }
        engine.queue.async { engine.restExtended() }
    }
    func markTalking() { mark("speech") }
    /// One tap, no text: nothing is typed while recording (the keyboard clicks and buzzes).
    func markNote() { mark("note") }

    /// Fixes the rest reference and marks warmup_start; throws `DemoChainError` and changes nothing when the rest is
    /// too short.
    func startWorkout() throws {
        guard case .resting = state, !stopping, let engine else { throw DemoSessionError.notPrepared }
        let (started, t): (Double, UInt64) = try engine.queue.sync {
            try engine.startWorkout()
            return (engine.elapsedS, engine.hostNs(atElapsedS: engine.elapsedS))
        }
        try? events?.mark("warmup_start", atHostNs: t)
        workoutStartS = started
        state = .working
    }

    /// Stops. session_end carries this moment but is written by `stopped`, after the marks still waiting for their
    /// stamp, so it is the last row of events.csv. Also the automatic stop at 90 minutes; AudioCapture stops by
    /// itself on an interruption, a route loss or a write error, which lands in the same place (`stopped`). Leaving
    /// the app or locking the phone does not stop a session. A second call does nothing.
    func stop(note: String? = nil, auto: Bool = false) {
        guard recording, !stopping else { return }
        stopping = true
        autoStopRequested = auto
        awayAtStop = !Self.appIsActive
        stopNote = note
        stopNs = HostClock.nowNanoseconds()
        holdForEnd()
        if isFake { stopped(reason: nil, capture: nil, anchor: nil) } else { audio.stop(reason: .user) }   // → onStopped → stopped
    }

    /// Writes demo.json and the checksum list over every file in the bundle. Called once at the end with no rating;
    /// call again to add the rating and the pulse check (with the tally tapped during it).
    func finish(rating: Int?, pulseCheck: Int?, pulseCheckTapped: Int) throws {
        guard let bundleURL else { throw DemoSessionError.notPrepared }
        var rec = DemoRecord(setup: setup, age: age, counts: counts, restingHR: restingHR,
                             modelSHA256: model?.sha256 ?? "none", appBuild: Self.appBuild)
        rec.countsTapped = countsTapped
        rec.rating = rating
        rec.pulseCheckCount = pulseCheck
        rec.pulseCheckTapped = pulseCheckTapped
        rec.lastShownHRR = lastShown
        rec.anchorErrorMs = anchorErrorMs
        rec.endedBy = endedBy
        rec.endedWhileAway = endedBy == nil ? nil : endedWhileAway
        try rec.jsonData().write(to: bundleURL.appendingPathComponent("demo.json"), options: .atomic)
        _ = try Checksums.writeList(bundle: bundleURL, files: DemoLiveLog.bundleFiles(bundleURL))
    }

    // MARK: Internals

    /// The chain takes the mark at its own audio position; events.csv gets the host time of that same position, so the
    /// offline scorer places the mark where the phone did (a host-time stamp would land about one tap buffer later).
    private func mark(_ label: String, note: String? = nil) {
        guard recording, !stopping else { return }
        guard let engine else { try? events?.mark(label, note: note); return }
        let id = nextMarkID
        nextMarkID += 1
        unwritten[id] = (label, note)
        let done = Self.onMarked(self, id)
        engine.queue.async { engine.mark(label, id: id, done: done) }
    }

    fileprivate func writeMark(_ id: Int, at t: UInt64) {
        guard let m = unwritten.removeValue(forKey: id) else { return }
        try? events?.mark(m.label, note: m.note, atHostNs: t)
    }

    fileprivate func apply(_ u: EngineUpdate) {
        guard recording else { return }
        elapsedS = u.elapsedS
        if !stopping, DemoFlow.shouldAutoStop(elapsedS: elapsedS) {
            // Exactly the person's stop; only the summary line and demo.json's ended_by differ.
            stop(auto: true)
            return
        }
        if let n = u.usable { usableRestReadings = n }
        if let db = u.levelDbfs { levelDbfs = db }
        if u.failed { latest = nil; return }
        for r in u.readings {
            latest = r
            if r.phase == .workout {
                let v = DemoDisplay.current(r)
                shownHistory.append(v)
                if let v { lastShown = v }
            }
        }
    }

    fileprivate func setLevel(_ db: Float) { levelDbfs = db }

    fileprivate func routeNotice(_ msg: String) {
        // Logged as a note, which masks; the chain hears the same mark so phone and Mac agree.
        mark("note", note: msg)
    }

    /// The single end path: closes every file, writes demo.json and the checksums, and hands over to the pulse check or
    /// the summary.
    /// capture: the reason the shared capture gave (nil in the fake session). anchor: AudioCapture's real audio anchor,
    /// to record how far the mark-time estimate was off.
    fileprivate func stopped(reason: String?, capture: EndReason?, anchor: AudioAnchor?) {
        guard recording else { return }
        // Every end path, also the capture's own error stops, which no notification announces: background time
        // until the files are closed (given back at the end of this function).
        holdForEnd()
        stopping = true
        recording = false
        let end = DemoFlow.sessionEnd(autoStop: autoStopRequested, capture: capture)
        endedBy = end
        // A stop that was asked for counts from the moment it was asked; the capture's own end from now (it reports
        // one main-queue turn after it stopped).
        endedWhileAway = (end == .stop || end == .autoStop) ? (awayAtStop ?? !Self.appIsActive) : !Self.appIsActive
        autoStopped = end == .autoStop
        UIApplication.shared.isIdleTimerDisabled = false
        var notes: [String] = stopNote.map { [$0] } ?? []
        if let reason { notes.append(reason) }
        var endNs = stopNs ?? HostClock.nowNanoseconds()
        var readings: [DemoReading] = []
        if let engine {
            // Every mark the chain accepted reaches events.csv, stamped where the chain took it.
            let r = engine.queue.sync { () -> (readings: [DemoReading], error: String?, stamps: [Int: UInt64], anchor: UInt64?) in
                engine.flushPending()
                engine.end()
                let log = engine.closeLog()
                return (log.readings, log.error, engine.stamps, (engine as? ChainEngine)?.anchorNs)
            }
            readings = r.readings
            if let e = r.error { notes.append("The live log could not be written: \(e)") }
            // Their stamps are kept as the chain took them (phone and Mac must mask the same windows); session_end
            // follows them in both row order and time.
            for (id, m) in unwritten.sorted(by: { $0.key < $1.key }) {
                let t = r.stamps[id] ?? endNs
                try? events?.mark(m.label, note: m.note, atHostNs: t)
                endNs = max(endNs, t)
            }
            unwritten = [:]
            if let est = r.anchor, let real = anchor?.hostTimeNs {
                anchorErrorMs = (Double(est) - Double(real)) / 1e6
            }
        }
        try? events?.mark("session_end", atHostNs: endNs)
        do { _ = try events?.close() } catch { notes.append("events.csv could not be closed: \(error)") }
        events = nil
        filesClosed = true
        do { try finish(rating: nil, pulseCheck: nil, pulseCheckTapped: 0) } catch { notes.append("demo.json could not be written: \(error)") }
        endNote = notes.isEmpty ? nil : notes.joined(separator: " ")
        bundleName = bundleURL?.lastPathComponent
        self.readings = readings
        state = .ended(DemoSummary(readings: readings))
        unwatchEnd()
        releaseEndTask()
    }

    /// The shared AudioCapture ends the recording itself on an interruption or a route loss and reports it one
    /// main-queue turn later; background time is asked for as soon as either is announced, so the end path can close
    /// the files when this happens with the app away. Given back at once when the recording went on.
    private func watchForEnd() {
        let nc = NotificationCenter.default, s = AVAudioSession.sharedInstance()
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            endWatch.append(nc.addObserver(forName: name, object: s, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.recording else { return }
                    self.holdForEnd()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, self.recording, !self.stopping else { return }
                            self.releaseEndTask()
                        }
                    }
                }
            })
        }
    }

    private func unwatchEnd() {
        endWatch.forEach(NotificationCenter.default.removeObserver)
        endWatch = []
    }

    private func holdForEnd() {
        guard !isFake, endTask == .invalid else { return }
        endTask = UIApplication.shared.beginBackgroundTask(withName: "end demo session") { [weak self] in
            MainActor.assumeIsolated { self?.releaseEndTask() }
        }
    }

    private func releaseEndTask() {
        guard endTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(endTask)
        endTask = .invalid
    }

    /// In front and taking touches: not in the background, and not inactive (the lock screen coming up, the app
    /// switcher, a system sheet over the app).
    private static var appIsActive: Bool { UIApplication.shared.applicationState == .active }

    /// Created and excluded from backup each time (DemoFlow.sessionRoot), before any bundle is made in it.
    private static func root(fake: Bool) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return try DemoFlow.sessionRoot(documents: docs, fake: fake)
    }

    private static var appBuild: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "0") (\(i?["CFBundleVersion"] as? String ?? "0"))"
    }

    private func makeFakeEngine() -> ReadingEngine {
        #if DEBUG
        return FakeEngine(noBreath: DebugOptions.fakeNoBreath, speed: DebugOptions.speed, restS: Double(setup.restSeconds))
        #else
        fatalError("the fake session exists only in DEBUG builds")
        #endif
    }

    // The callbacks are built outside the main actor: the tap callback runs on the audio thread and only hands a copy
    // to the chain's queue; the others arrive on main and are applied there.
    nonisolated private static func updateHandler(_ s: DemoSession) -> (EngineUpdate) -> Void {
        { [weak s] u in DispatchQueue.main.async { MainActor.assumeIsolated { s?.apply(u) } } }
    }

    nonisolated private static func onMarked(_ s: DemoSession, _ id: Int) -> (UInt64) -> Void {
        { [weak s] t in DispatchQueue.main.async { MainActor.assumeIsolated { s?.writeMark(id, at: t) } } }
    }

    nonisolated private static func wire(_ audio: AudioCapture, to s: DemoSession, engine: ChainEngine) {
        audio.onDisplaySamples = { [weak engine] samples in engine?.feed(samples) }
        audio.onLevel = { [weak s] db in MainActor.assumeIsolated { s?.setLevel(db) } }
        audio.onRouteNotice = { [weak s] msg in MainActor.assumeIsolated { s?.routeNotice(msg) } }
        audio.onStopped = { [weak s] md in
            MainActor.assumeIsolated {
                let why: String?
                switch md.endedBy {
                case .user?, nil: why = nil
                case .interruption?: why = "The recording ended: another app or a call took the microphone."
                case .routeChange?: why = "The recording ended: the microphone was unplugged or changed."
                case .error?: why = "The recording ended with an error: \(md.error ?? "unknown")."
                }
                s?.stopped(reason: why, capture: md.endedBy, anchor: md.audioAnchor)
            }
        }
    }
}
