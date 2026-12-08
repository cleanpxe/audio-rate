import Foundation
import Combine
import UIKit
import AudioRateCore

@MainActor
final class CaptureViewModel: ObservableObject {
    enum Phase: Equatable { case idle, configuring, ready, blocked, recording, stopped }

    @Published var phase: Phase = .idle
    @Published var readbacks: CaptureReadbacks?
    @Published var faults: [CaptureFault] = []
    @Published var errorText: String?
    @Published var elapsedS: Int = 0
    @Published var peakDbfs: Float = -120
    @Published var bundlePath: String?
    @Published var summary: AudioSummary?
    @Published var imu: ImuSummary?
    @Published var forceWrongMode = false   // Debug: acceptance test 2 (a wrong session mode must block)

    // Session setup (the minimal part of the sheet; the participant code is never remembered)
    @Published var setup = SessionSetup(participantCode: "", phoneRole: .A, placement: .desk, distanceCm: nil, experimenter: "", note: "")
    @Published var setupProblems: [String] = []

    // Pre-flight (gates Record)
    @Published var preflight: [PreflightItem] = []
    @Published var otherBluetoothOff = false { didSet { refreshPreflight() } }
    @Published var referenceReady = false { didSet { refreshPreflight() } }
    var canRecord: Bool { phase == .ready && Preflight.canRecord(preflight) }

    // Runbook (recording screen)
    @Published var timeline: [TimelineItem] = []
    @Published var currentStep: ProtocolStep?
    @Published var stepElapsed: Double?
    @Published var rpeDueIn: Double?
    @Published var nextTitle: String?
    @Published var undoLabel: String?
    @Published var inStages = false
    @Published var isEnded = false
    @Published var skipTargets: [String] = []
    @Published var lastEvent: String?
    @Published var eventCount = 0
    @Published var knockCheck: ImpulseCheck.Result?
    @Published var clapCheck: ImpulseCheck.Result?
    @Published var knockPending = false
    @Published var clapPending = false
    @Published var shareURL: URL?

    // Home (H3) and configure sheet (C3)
    @Published var bundles: [BundleSummary] = []
    @Published var exported: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "exported_bundles") ?? [])
    @Published var configureOpen = false
    @Published var detailBundle: BundleSummary?
    @Published var sessionConfirmed = false
    @Published var strapSkipped = false
    var sessionValid: Bool { setup.validate().isEmpty }
    var isTestSession: Bool { setup.participantCode == "TEST" }
    var strapDone: Bool { (strapState == .ready && strapSignalGood) || (strapSkipped && isTestSession) }
    var checksDone: Bool { phase == .ready && Preflight.canRecord(preflight) }
    var recordMissing: [String] {
        if phase == .blocked { return ["readbacks"] }
        return RecordReadiness.missing(sessionValid: sessionValid && sessionConfirmed, strapDone: strapDone,
                                       checksRan: phase == .ready, preflight: preflight)
    }
    var canStartRecording: Bool { recordMissing.isEmpty && canRecord }

    // Strap (optional instrument)
    @Published var strapState: StrapClient.State = .idle
    @Published var strapHR: Int?
    /// RR arriving at a plausible HR (StrapSignal) — the readiness test. The H10 contact flag is shown, never gated on.
    @Published var strapSignalGood = false
    @Published var strapContactFlag: Bool?
    private var strapSignal = StrapSignal()
    @Published var strapBattery: Int?
    @Published var foundStraps: [StrapClient.FoundStrap] = []
    @Published var lastStrapId: String? = UserDefaults.standard.string(forKey: "strap_device_id")
    @Published var manualStrapId: String = ""   // Debug fallback
    @Published var strapSummary: StrapSummary?
    @Published var strapError: String?
    @Published var strapBluetooth: String = ""
    @Published var strapWaiting: String = ""
    @Published var strapLog: [String] = []

    private let capture = CaptureSession()
    let live = LiveGraphsModel()
    private var timer: Timer?
    private var bundleURL: URL?
    private var hapticKeys = Set<String>()   // one buzz per step milestone

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        capture.strap.onStateChange = { [weak self] s in
            guard let self else { return }
            self.strapState = s
            self.strapBattery = self.capture.strap.batteryPercent
            if s == .idle || s == .connecting || s == .seeking { self.strapHR = nil; self.strapSignal.reset(); self.strapSignalGood = false; self.strapContactFlag = nil }
            self.refreshPreflight()
            self.maybeRunChecks()
        }
        capture.strap.onHeartRate = { [weak self] hr, contact, hasRR in
            guard let self else { return }
            let now = HostClock.nowNanoseconds()
            self.strapSignal.add(tNs: now, hr: hr, hasRR: hasRR, contactFlag: contact)
            let good = self.strapSignal.isGood(now: now)
            let contactChanged = good != self.strapSignalGood
            self.strapHR = hr; self.strapSignalGood = good; self.strapContactFlag = contact
            self.strapBattery = self.capture.strap.batteryPercent
            if contactChanged { self.refreshPreflight(); self.maybeRunChecks() }
        }
        capture.strap.onError = { [weak self] msg in self?.strapError = msg }
        capture.strap.onDiagnostics = { [weak self] in self?.refreshStrapDiagnostics() }
        capture.strap.onFound = { [weak self] list in
            guard let self else { return }
            self.foundStraps = list.sorted { a, b in
                if a.id == self.lastStrapId { return true }
                if b.id == self.lastStrapId { return false }
                return a.rssi > b.rssi
            }
        }
        capture.onLevel = { [weak self] dbfs in self?.peakDbfs = dbfs }
        capture.onStopped = { [weak self] md in
            guard let self else { return }
            self.timer?.invalidate(); self.timer = nil
            self.live.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            self.summary = md.audio
            self.imu = md.imu
            self.strapSummary = md.strap
            self.shareURL = self.bundleURL
            if let err = md.error { self.errorText = err }
            self.phase = .stopped
            self.configureOpen = false
            self.refreshBundles()
            self.detailBundle = self.bundles.first { $0.url.lastPathComponent == self.bundleURL?.lastPathComponent }
        }
        restoreSetup()
    }

    private var sessionsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sessions", isDirectory: true)
    }

    // MARK: Session

    /// Validate the setup → new bundle named by the code → configure → validate readbacks. Ends in .ready or .blocked.
    func startSession() async {
        setupProblems = setup.validate()
        guard setupProblems.isEmpty else { return }
        rememberSetup()
        phase = .configuring
        errorText = nil; faults = []; readbacks = nil; summary = nil; imu = nil; strapSummary = nil; shareURL = nil
        guard await capture.requestPermission() else {
            errorText = CaptureError.permissionDenied.description
            phase = .blocked
            return
        }
        do {
            let url = try BundlePaths.createBundle(root: sessionsRoot, code: setup.participantCode, date: Date())
            bundleURL = url
            bundlePath = "Documents/sessions/" + url.lastPathComponent
            readbacks = try capture.prepare(setup: setup, bundleURL: url, forceWrongMode: forceWrongMode)
            phase = .ready
            refreshPreflight()
        } catch let e as CaptureError {
            if case .readbacksFailed(let f) = e { faults = f }
            errorText = e.description
            phase = .blocked
        } catch {
            errorText = error.localizedDescription
            phase = .blocked
        }
    }

    private func rememberSetup() {
        let d = UserDefaults.standard
        d.set(setup.phoneRole.rawValue, forKey: "setup_role")
        d.set(setup.placement.rawValue, forKey: "setup_placement")
        if let dist = setup.distanceCm { d.set(dist, forKey: "setup_distance") } else { d.removeObject(forKey: "setup_distance") }
        d.set(setup.experimenter, forKey: "setup_experimenter")
    }

    private func restoreSetup() {
        let d = UserDefaults.standard
        if let r = d.string(forKey: "setup_role"), let role = PhoneRole(rawValue: r) { setup.phoneRole = role }
        if let p = d.string(forKey: "setup_placement"), let pl = Placement(rawValue: p) { setup.placement = pl }
        setup.distanceCm = d.object(forKey: "setup_distance") != nil ? d.double(forKey: "setup_distance") : nil
        setup.experimenter = d.string(forKey: "setup_experimenter") ?? ""
    }

    // MARK: Pre-flight

    func refreshPreflight() {
        guard phase == .ready else { return }
        let level = UIDevice.current.batteryLevel
        let battery: Int? = level < 0 ? nil : Int((level * 100).rounded())
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let free = (try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        preflight = Preflight.evaluate(PreflightInputs(
            participantCode: setup.participantCode, readbacksOk: faults.isEmpty && readbacks != nil,
            strapReady: strapState == .ready, strapSignal: strapSignalGood,
            batteryPercent: battery, freeBytes: free,
            otherBluetoothOff: otherBluetoothOff, referenceReady: referenceReady))
    }

    // MARK: Recording

    func record() {
        refreshPreflight()
        guard canRecord else { return }
        capture.preflight = preflight
        do {
            try capture.start()
            configureOpen = false
            elapsedS = 0
            lastEvent = "recording_start"
            knockCheck = nil; clapCheck = nil; hapticKeys.removeAll()
            phase = .recording
            UIApplication.shared.isIdleTimerDisabled = true   // fix 6: no auto-lock mid-session
            refreshRunbook()
            live.start(feed: capture.live)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.elapsedS += 1
                    self.refreshRunbook()
                }
            }
        } catch {
            errorText = (error as? CaptureError)?.description ?? error.localizedDescription
            phase = .blocked
        }
    }

    func stop() {
        guard phase == .recording else { return }
        capture.stop(reason: .user, error: nil)
    }

    // MARK: Home and configure sheet

    func newSession() {
        discardPreparedIfUnused()
        phase = .idle
        setup.participantCode = ""
        sessionConfirmed = false; strapSkipped = false
        otherBluetoothOff = false; referenceReady = false
        errorText = nil; faults = []; readbacks = nil; preflight = []
        summary = nil; imu = nil; strapSummary = nil
        configureOpen = true
    }

    /// Sheet dismissed without recording: remove the prepared-but-unused folder.
    func cancelConfigure() {
        guard phase != .recording else { configureOpen = false; return }
        discardPreparedIfUnused()
        phase = .idle
        configureOpen = false
        refreshBundles()
    }

    /// Any edit to the session re-opens it and invalidates checks made under the old values.
    func setupChanged() {
        sessionConfirmed = false
        if phase == .ready || phase == .blocked || phase == .configuring {
            discardPreparedIfUnused()
            phase = .idle; readbacks = nil; faults = []; preflight = []; errorText = nil
        }
    }

    func confirmSession() {
        setupProblems = setup.validate()
        guard setupProblems.isEmpty else { return }
        sessionConfirmed = true
        maybeRunChecks()
    }

    func skipStrap() {
        guard isTestSession else { return }
        strapSkipped = true
        maybeRunChecks()
    }

    /// Checks run on their own once Session is confirmed and Strap is done (C3).
    func maybeRunChecks() {
        guard configureOpen, phase == .idle, sessionConfirmed, sessionValid, strapDone else { return }
        Task { await startSession() }
    }

    func retryChecks() {
        discardPreparedIfUnused()
        phase = .idle; faults = []; readbacks = nil; errorText = nil
        maybeRunChecks()
    }

    private func discardPreparedIfUnused() {
        guard phase != .recording, let url = bundleURL, BundleIndex.isUnusedPrepared(url) else { return }
        try? BundleIndex.delete(url, root: sessionsRoot)
        bundleURL = nil
    }

    func refreshBundles() { bundles = BundleIndex.scan(root: sessionsRoot) }

    func setExported(_ folder: String, _ on: Bool) {
        if on { exported.insert(folder) } else { exported.remove(folder) }
        UserDefaults.standard.set(Array(exported), forKey: "exported_bundles")
    }

    func delete(_ b: BundleSummary) {
        do { try BundleIndex.delete(b.url, root: sessionsRoot) } catch { errorText = "delete failed: \(error)" }
        setExported(b.folder, false)
        if detailBundle?.folder == b.folder { detailBundle = nil }
        refreshBundles()
    }

    /// Delete a selection (the home's checker mode). Each folder still goes through BundleIndex.delete.
    func deleteMany(_ folders: Set<String>) {
        for b in bundles where folders.contains(b.folder) { delete(b) }
    }

    func deleteCopied() {
        for b in bundles where exported.contains(b.folder) { delete(b) }
    }

    /// The instrument summaries of the recording just made, when `b` is that bundle.
    func isLatest(_ b: BundleSummary) -> Bool { bundlePath?.hasSuffix(b.folder) == true && summary != nil }

    // MARK: Runbook

    private func refreshRunbook() {
        let r = capture.events.runbook
        let now = HostClock.nowNanoseconds()
        timeline = r.timeline()
        currentStep = r.currentStep
        stepElapsed = r.elapsedInStep(now: now)
        rpeDueIn = r.rpeDueIn(now: now)
        nextTitle = r.nextTitle
        undoLabel = r.undoLabel
        inStages = r.sequence.inStages
        isEnded = r.sequence.isEnded
        skipTargets = r.skipTargets
        eventCount = capture.events.count
        // fix 3: one buzz when the planned time is reached, one when an RPE falls due
        if let step = r.currentStepMark, let info = currentStep {
            if let planned = info.plannedS, let e = stepElapsed, e >= planned { buzzOnce("\(step.tNs)-planned", .warning) }
            if let due = rpeDueIn, due <= 0 {
                let taken = r.marks.filter { $0.tNs >= step.tNs && $0.label.hasPrefix("rpe_") }.count
                buzzOnce("\(step.tNs)-rpe-\(taken)", .success)
            }
        }
    }

    private func buzzOnce(_ key: String, _ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard !hapticKeys.contains(key) else { return }
        hapticKeys.insert(key)
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }

    private func mark(_ body: () throws -> RunbookMark?) {
        guard phase == .recording else { return }
        do {
            if let m = try body() { lastEvent = m.label; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            refreshRunbook()
        } catch { errorText = "event: \(error)" }
    }

    /// Fix 1: bound to the hold-to-advance button. After session_end the same button stops the recording.
    func markNext() {
        if isEnded { stop(); return }
        mark { try capture.events.next() }
        if currentStep?.kind == .sync { knockCheck = nil; clapCheck = nil }
    }
    func markEndStages() { mark { try capture.events.endStages() } }
    /// Jump forward (More › Skip to…); an ordinary mark, so Undo takes it back.
    func skip(to label: String) { mark { try capture.events.skip(to: label) } }
    /// More › End session: marks session_end from anywhere; the hold button then becomes Stop recording.
    func endSession() { skip(to: "session_end") }
    func markRPE() { mark { try capture.events.rpe() } }
    func markFree(_ label: String, note: String? = nil) { mark { try capture.events.free(label, note: note) } }

    /// Fix 5: mark, then check the live audio (heard) and accelerometer (felt) around the mark.
    func markKnock() {
        markFree("knock")
        guard let t = capture.events.runbook.marks.last?.tNs else { return }
        knockPending = true; knockCheck = nil
        capture.live.impulse(markNs: t, needFelt: true) { r in
            Task { @MainActor [weak self] in self?.knockCheck = r; self?.knockPending = false }
        }
    }
    func markClap() {
        markFree("clap")
        guard let t = capture.events.runbook.marks.last?.tNs else { return }
        clapPending = true; clapCheck = nil
        capture.live.impulse(markNs: t, needFelt: false) { r in
            Task { @MainActor [weak self] in self?.clapCheck = r; self?.clapPending = false }
        }
    }

    /// Fix 2: undo the latest mark (logged as an `undo` event).
    func undo() {
        let undone = capture.events.runbook.undoLabel
        mark { try capture.events.undo() }
        if undone == "knock" { knockCheck = nil }
        if undone == "clap" { clapCheck = nil }
        lastEvent = undone.map { "undo \($0)" }
    }

    func abort(note: String) { guard phase == .recording else { return }; markFree("aborted", note: note); stop() }

    #if DEBUG
    /// Simulator screenshot aid (-uiPreviewRecording): fills the recording screen from a fake runbook at stage 2.
    /// Touches no capture component; the simulator can't pass the readbacks, so this is the only way to see the screen there.
    func previewRecording() {
        let s: UInt64 = 1_000_000_000, now = HostClock.nowNanoseconds(), t0 = now - 1000 * s
        var r = RunbookState()
        r.next(at: t0); r.next(at: t0 + 300 * s); r.next(at: t0 + 366 * s)
        r.free("knock", note: nil, at: t0 + 370 * s); r.free("clap", note: nil, at: t0 + 375 * s)
        r.next(at: t0 + 380 * s); r.next(at: t0 + 560 * s)
        r.next(at: t0 + 740 * s); r.rpe(at: t0 + 920 * s); r.next(at: now - 161 * s)
        setup.participantCode = "TEST"
        timeline = r.timeline(); currentStep = r.currentStep; stepElapsed = r.elapsedInStep(now: now)
        rpeDueIn = r.rpeDueIn(now: now); nextTitle = r.nextTitle; undoLabel = r.undoLabel
        inStages = r.sequence.inStages; isEnded = r.sequence.isEnded; skipTargets = r.skipTargets
        elapsedS = 1000; strapHR = 74; strapSignalGood = true
        phase = .recording
    }
    #endif

    // MARK: Strap

    func seekStrap() {
        strapError = nil
        capture.strap.seek()
        refreshStrapDiagnostics()
    }
    func stopSeekingStrap() { capture.strap.stopSeek() }
    func connectStrap(id: String) {
        strapError = nil
        UserDefaults.standard.set(id, forKey: "strap_device_id")
        lastStrapId = id
        capture.strap.connect(deviceId: id)
    }
    func disconnectStrap() {
        guard phase != .recording else { return }   // stop the recording first; streams must end before disconnect
        capture.strap.disconnect()
    }
    func refreshStrapDiagnostics() {
        let s = capture.strap
        let power = s.bluetoothPoweredOn.map { $0 ? "powered on" : "POWERED OFF" } ?? "power state unknown"
        strapBluetooth = "\(s.bluetoothAuthorization) · \(power)"
        strapWaiting = s.featuresWaitingText
        strapLog = s.recentLog
    }
}
