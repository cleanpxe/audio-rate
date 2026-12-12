import XCTest
@testable import AudioRateCore

final class DemoFlowTests: XCTestCase {
    // MARK: Background and the automatic stop

    func testARecordingSessionKeepsItsCheckInTheBackground() {
        XCTAssertFalse(DemoFlow.discardsPreparedCheckOnBackground(recording: true))
        XCTAssertTrue(DemoFlow.discardsPreparedCheckOnBackground(recording: false))
    }

    func testAutoStopAtNinetyMinutesOfRecording() {
        XCTAssertEqual(DemoFlow.autoStopAfterS, 5400)
        XCTAssertFalse(DemoFlow.shouldAutoStop(elapsedS: 0))
        XCTAssertFalse(DemoFlow.shouldAutoStop(elapsedS: 5399.9))
        XCTAssertTrue(DemoFlow.shouldAutoStop(elapsedS: 5400))
        XCTAssertTrue(DemoFlow.shouldAutoStop(elapsedS: 6000))
        XCTAssertFalse(DemoFlow.shouldAutoStop(elapsedS: .nan))
        XCTAssertEqual(DemoFlow.autoStopMessage, "Stopped automatically after 90 minutes.")
    }

    func testStepsThatRelyOnAPassedMicrophoneCheck() {
        // After the microphone step and before the rest: a check lost in the background sends these back to it.
        XCTAssertTrue(DemoFlow.reliesOnMicCheck(.age, setup: .full))
        XCTAssertTrue(DemoFlow.reliesOnMicCheck(.findPulse, setup: .full))
        XCTAssertTrue(DemoFlow.reliesOnMicCheck(.age, setup: .quick))
        for s in [DemoStep.welcome, .consent, .microphone, .rest, .counts, .ready, .workout, .pulseCheck, .summary] {
            XCTAssertFalse(DemoFlow.reliesOnMicCheck(s, setup: .full), "\(s)")
        }
        XCTAssertFalse(DemoFlow.reliesOnMicCheck(.findPulse, setup: .quick))   // not a quick-setup step
    }

    // MARK: How the session ended (R18)

    func testSessionEndNamesWhatReallyEndedTheRecording() {
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: false, capture: .user), .stop)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: false, capture: nil), .stop)            // the fake session
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: true, capture: .user), .autoStop)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: true, capture: nil), .autoStop)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: false, capture: .interruption), .interruption)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: false, capture: .routeChange), .routeChange)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: false, capture: .error), .error)
        // An automatic stop that raced the capture's own end: the capture's reason is the one that happened.
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: true, capture: .interruption), .interruption)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: true, capture: .routeChange), .routeChange)
        XCTAssertEqual(DemoFlow.sessionEnd(autoStop: true, capture: .error), .error)
        XCTAssertEqual(DemoFlow.SessionEnd.allCases.map(\.rawValue),
                       ["stop", "auto_stop_90min", "interruption", "route_change", "error"])
    }

    func testPulseCheckIsSkippedWhenTheSessionEndedAwayOrByItself() {
        // Only "immediately after stopping" makes a pulse check worth taking.
        for end in DemoFlow.SessionEnd.allCases {
            XCTAssertTrue(DemoFlow.skipsPulseCheck(endedBy: end, endedWhileAway: true), "\(end)")
        }
        XCTAssertTrue(DemoFlow.skipsPulseCheck(endedBy: .autoStop, endedWhileAway: false))
        XCTAssertFalse(DemoFlow.skipsPulseCheck(endedBy: .stop, endedWhileAway: false))
        for end in [DemoFlow.SessionEnd.interruption, .routeChange, .error] {
            XCTAssertFalse(DemoFlow.skipsPulseCheck(endedBy: end, endedWhileAway: false), "\(end)")   // as before R18
        }
    }

    func testStepAfterTheSessionEnded() {
        func after(_ setup: SetupMode, workout: Bool, _ end: DemoFlow.SessionEnd, away: Bool) -> DemoStep {
            DemoFlow.stepAfterEnd(setup: setup, workoutStarted: workout, endedBy: end, endedWhileAway: away)
        }
        XCTAssertEqual(after(.full, workout: true, .stop, away: false), .pulseCheck)
        XCTAssertEqual(after(.full, workout: true, .interruption, away: false), .pulseCheck)
        XCTAssertEqual(after(.full, workout: true, .stop, away: true), .summary)
        XCTAssertEqual(after(.full, workout: true, .autoStop, away: false), .summary)
        XCTAssertEqual(after(.full, workout: true, .autoStop, away: true), .summary)
        XCTAssertEqual(after(.full, workout: true, .interruption, away: true), .summary)
        XCTAssertEqual(after(.full, workout: true, .routeChange, away: true), .summary)
        XCTAssertEqual(after(.full, workout: true, .error, away: true), .summary)
        XCTAssertEqual(after(.full, workout: false, .stop, away: false), .summary)      // stopped before the workout
        XCTAssertEqual(after(.quick, workout: true, .stop, away: false), .summary)      // no pulse check in quick
        XCTAssertEqual(after(.quick, workout: true, .autoStop, away: true), .summary)
    }

    func testDemoRecordSaysHowTheSessionEnded() throws {
        var rec = DemoRecord(setup: .full, age: 30, counts: [17, 17], restingHR: 68, modelSHA256: "a", appBuild: "x")
        var obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertTrue(obj["ended_by"] is NSNull)                          // not set: never guessed
        XCTAssertTrue(obj["ended_while_away"] is NSNull)
        rec.endedBy = .autoStop; rec.endedWhileAway = true
        obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertEqual(obj["ended_by"] as? String, "auto_stop_90min")
        XCTAssertEqual(obj["ended_while_away"] as? Bool, true)
        rec.endedBy = .stop; rec.endedWhileAway = false
        obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertEqual(obj["ended_by"] as? String, "stop")
        XCTAssertEqual(obj["ended_while_away"] as? Bool, false)
    }

    // MARK: Steps

    func testFullSetupFollowsTheElevenSteps() {
        XCTAssertEqual(DemoFlow.steps(for: .full), [.welcome, .consent, .microphone, .age, .findPulse, .rest, .counts,
                                                    .ready, .workout, .pulseCheck, .summary])
    }

    func testQuickSetupSteps() {
        let quick = DemoFlow.steps(for: .quick)
        XCTAssertEqual(quick, [.consent, .microphone, .age, .rest, .counts, .ready, .workout, .summary])
        for s in [DemoStep.welcome, .findPulse, .pulseCheck] { XCTAssertFalse(quick.contains(s), "\(s)") }
    }

    func testConsentIsInBothSetups() {
        for setup in SetupMode.allCases { XCTAssertTrue(DemoFlow.steps(for: setup).contains(.consent), "\(setup)") }
        XCTAssertEqual(DemoFlow.steps(for: .quick).first, .consent)
        XCTAssertEqual(DemoFlow.step(after: .welcome, setup: .full), .consent)
    }

    func testStepAfter() {
        XCTAssertEqual(DemoFlow.step(after: .consent, setup: .full), .microphone)
        XCTAssertEqual(DemoFlow.step(after: .age, setup: .full), .findPulse)
        XCTAssertEqual(DemoFlow.step(after: .age, setup: .quick), .rest)
        XCTAssertEqual(DemoFlow.step(after: .rest, setup: .quick), .counts)
        XCTAssertEqual(DemoFlow.step(after: .counts, setup: .full), .ready)
        XCTAssertEqual(DemoFlow.step(after: .workout, setup: .full), .pulseCheck)
        XCTAssertEqual(DemoFlow.step(after: .workout, setup: .quick), .summary)
        XCTAssertNil(DemoFlow.step(after: .summary, setup: .full))
        XCTAssertNil(DemoFlow.step(after: .findPulse, setup: .quick))   // not in the quick setup
    }

    func testBackIsUnavailableFromRestOnwards() {
        for setup in SetupMode.allCases {
            let steps = DemoFlow.steps(for: setup)
            let rest = steps.firstIndex(of: .rest)!
            for (i, s) in steps.enumerated() {
                let expected = i < rest
                XCTAssertEqual(DemoFlow.canGoBack(from: s, setup: setup), expected, "\(setup) \(s)")
                if !expected { XCTAssertNil(DemoFlow.backTarget(from: s, setup: setup), "\(setup) \(s)") }
                else if i == 0 { XCTAssertEqual(DemoFlow.backTarget(from: s, setup: setup), .chooser) }
                else { XCTAssertEqual(DemoFlow.backTarget(from: s, setup: setup), .step(steps[i - 1])) }
            }
        }
        // The first step returns to the chooser: nothing is recording yet.
        XCTAssertEqual(DemoFlow.backTarget(from: .welcome, setup: .full), .chooser)
        XCTAssertEqual(DemoFlow.backTarget(from: .consent, setup: .quick), .chooser)
        XCTAssertEqual(DemoFlow.backTarget(from: .consent, setup: .full), .step(.welcome))
        XCTAssertTrue(DemoFlow.canGoBack(from: .findPulse, setup: .full))
        XCTAssertFalse(DemoFlow.canGoBack(from: .rest, setup: .quick))
        XCTAssertFalse(DemoFlow.canGoBack(from: .counts, setup: .full))
        XCTAssertFalse(DemoFlow.canGoBack(from: .summary, setup: .full))
        XCTAssertFalse(DemoFlow.canGoBack(from: .findPulse, setup: .quick))  // not in this setup
    }

    // MARK: Session token (timers from an earlier session are ignored)

    func testCallbackFromAnEarlierSessionIsIgnored() {
        XCTAssertTrue(DemoFlow.acceptsCallback(from: 3, current: 3))
        XCTAssertFalse(DemoFlow.acceptsCallback(from: 2, current: 3))
    }

    // MARK: Stop during the counts

    func testCountsSettledOnStopKeepWhatCanBeResolved() {
        XCTAssertNil(DemoFlow.settleOnStop([], setup: .full))
        XCTAssertEqual(DemoFlow.settleOnStop([18], setup: .full), 72)          // one valid count
        XCTAssertEqual(DemoFlow.settleOnStop([17, 18], setup: .full), 70)
        XCTAssertNil(DemoFlow.settleOnStop([17, 20], setup: .full))            // disagree, no third: neither
        XCTAssertEqual(DemoFlow.settleOnStop([17, 20, 18], setup: .full), 72)
        XCTAssertEqual(DemoFlow.settleOnStop([18], setup: .quick), 72)
        XCTAssertNil(DemoFlow.settleOnStop([40], setup: .quick))               // out of range
    }


    // MARK: Live status

    func testLiveStatusWaitsForTheFirstWorkoutReading() {
        XCTAssertEqual(DemoFlow.liveStatus(current: nil, workoutReadings: 0), .waiting)
        XCTAssertEqual(DemoFlow.liveStatus(current: nil, workoutReadings: 3), .noReading)
        XCTAssertEqual(DemoFlow.liveStatus(current: 42, workoutReadings: 3), .reading)
    }

    func testStoppedBeforeTheWorkout() {
        let rest = DemoReading(window: 0, startS: 0, endS: 10, phase: .rest, masked: false,
                               hand: HandMeasurements(breathsPerMin: 14, modulationDb: 1, centroidHz: 1, highBandDbfs: -50),
                               inputs: nil, rawHRR: 0, shownHRR: 0)
        XCTAssertTrue(DemoFlow.stoppedBeforeWorkout([rest]))
        XCTAssertTrue(DemoFlow.stoppedBeforeWorkout([]))
        XCTAssertFalse(DemoFlow.stoppedBeforeWorkout([rest, reading(2, inputs: nil, shown: 40)]))
    }

    func testProgressRunsFromFirstToLastStep() {
        XCTAssertEqual(DemoFlow.progress(at: .welcome, setup: .full), 1.0 / 11, accuracy: 1e-12)
        XCTAssertEqual(DemoFlow.progress(at: .summary, setup: .full), 1, accuracy: 1e-12)
        XCTAssertEqual(DemoFlow.progress(at: .consent, setup: .quick), 1.0 / 8, accuracy: 1e-12)
        XCTAssertEqual(DemoFlow.progress(at: .findPulse, setup: .quick), 0)
    }

    // MARK: Counts (check 8)

    func testCountsAskedPerSetup() {
        XCTAssertEqual(DemoFlow.countsAsked(.full), 2)
        XCTAssertEqual(DemoFlow.countsAsked(.quick), 1)
        XCTAssertFalse(DemoFlow.countCanBeSkipped(.full))
        XCTAssertTrue(DemoFlow.countCanBeSkipped(.quick))
        XCTAssertEqual(DemoFlow.countStart, 17)
        XCTAssertTrue(PulseCount.countRange.contains(DemoFlow.countStart))
    }

    func testThirdCountInsertedWhenCountsDisagree() {
        XCTAssertEqual(DemoFlow.countsResult([17, 20], setup: .full), .askThird)
        XCTAssertEqual(DemoFlow.countsResult([17, 19], setup: .full), .askThird)
        XCTAssertEqual(DemoFlow.countsResult([17, 18], setup: .full), .done(restingHR: 70))
        XCTAssertEqual(DemoFlow.countsResult([17, 20, 18], setup: .full), .done(restingHR: 72))
        // The flow goes on to Ready only once the third count is in.
        XCTAssertEqual(DemoFlow.step(after: .counts, setup: .full), .ready)
    }

    func testCountsOutOfRangeBlockContinueWithPulseCountsMessage() {
        guard case .invalid(let msg) = DemoFlow.countsResult([17, 40], setup: .full) else { return XCTFail() }
        XCTAssertEqual(PulseCount.resolve([17, 40]), .invalid(msg))
        guard case .invalid = DemoFlow.countsResult([5], setup: .quick) else { return XCTFail() }
        guard case .invalid = DemoFlow.countsResult([17], setup: .full) else { return XCTFail("full needs two") }
        guard case .invalid = DemoFlow.countsResult([], setup: .full) else { return XCTFail("full cannot skip") }
        guard case .invalid = DemoFlow.countsResult([17, 18], setup: .quick) else { return XCTFail("quick takes one") }
    }

    func testQuickCountCanBeSkipped() {
        XCTAssertEqual(DemoFlow.countsResult([], setup: .quick), .done(restingHR: nil))
        XCTAssertEqual(DemoFlow.countsResult([18], setup: .quick), .done(restingHR: 72))
        XCTAssertEqual(DemoFlow.step(after: .counts, setup: .quick), .ready)
        // No resting HR: no bpm, ever.
        XCTAssertNil(DemoFlow.estimatedBpm(shown: 50, restingHR: nil, age: 21))
    }

    // MARK: Estimated bpm (one value for the live line and demo.json)

    func testEstimatedBpmUsesTheShownWholeNumberAndRounds() {
        // 49.6 shows as 50: 70 + 0.5 x (193.3 - 70) = 131.65 -> 132.
        XCTAssertEqual(DemoFlow.estimatedBpm(shown: 49.6, restingHR: 70, age: 21), 132)
        XCTAssertNil(DemoFlow.estimatedBpm(shown: nil, restingHR: 70, age: 21))
        XCTAssertNil(DemoFlow.estimatedBpm(shown: 50, restingHR: 70, age: nil))
        XCTAssertNil(DemoFlow.estimatedBpm(shown: .nan, restingHR: 70, age: 21))
    }

    func testPulseCheck() {
        XCTAssertEqual(DemoFlow.pulseCheckBpm(30), 120)
        XCTAssertTrue(DemoFlow.pulseCheckRange.contains(DemoFlow.pulseCheckStart))
        XCTAssertTrue(DemoFlow.pulseCheckRange.contains(45))       // 180 bpm right after exercise
    }

    func testRatingRangeIsZeroToTen() {
        XCTAssertEqual(DemoFlow.ratingRange, 0...10)
        XCTAssertEqual(DemoFlow.stepRating(nil, by: 1), 0)
        XCTAssertNil(DemoFlow.stepRating(nil, by: -1))
        XCTAssertEqual(DemoFlow.stepRating(10, by: 1), 10)
        XCTAssertEqual(DemoFlow.stepRating(0, by: -1), 0)
        XCTAssertEqual(DemoFlow.stepRating(4, by: 1), 5)
    }

    func testBpmRangeOverTheShownReadings() {
        let r = DemoFlow.estimatedBpmRange(shown: [nil, 10, 50, nil, 30], restingHR: 70, age: 21)
        XCTAssertEqual(r?.low, DemoFlow.estimatedBpm(shown: 10, restingHR: 70, age: 21))
        XCTAssertEqual(r?.high, DemoFlow.estimatedBpm(shown: 50, restingHR: 70, age: 21))
        XCTAssertNil(DemoFlow.estimatedBpmRange(shown: [nil, 10], restingHR: nil, age: 21))
        XCTAssertNil(DemoFlow.estimatedBpmRange(shown: [nil, nil], restingHR: 70, age: 21))
    }

    func testTraceRunsSplitAtGaps() {
        XCTAssertEqual(DemoFlow.runs([1, 2, nil, nil, 3, nil, 4, 5]).map { $0.map(\.index) }, [[0, 1], [4], [6, 7]])
        XCTAssertEqual(DemoFlow.runs([nil]).count, 0)
    }

    // MARK: Microphone (Review Focus 2)

    func testMicAcceptsBuiltInAndWiredAtSupportedRates() {
        XCTAssertNil(DemoFlow.micRefusal(sampleRate: 48000, portType: "MicrophoneBuiltIn"))
        XCTAssertNil(DemoFlow.micRefusal(sampleRate: 16000, portType: "USBAudio"))
        XCTAssertNil(DemoFlow.micRefusal(sampleRate: 48000, portType: "MicrophoneWired"))
    }

    func testMicRefusesBluetooth() {
        for port in ["BluetoothHFP", "BluetoothLE", "BluetoothA2DPOutput"] {
            let msg = DemoFlow.micRefusal(sampleRate: 48000, portType: port)
            XCTAssertNotNil(msg, port)
            XCTAssertTrue(msg!.contains("Bluetooth"), msg!)
        }
    }

    func testMicRefusesRatesTheChainCannotRun() {
        let msg = DemoFlow.micRefusal(sampleRate: 44100, portType: "USBAudio")
        XCTAssertNotNil(msg)
        XCTAssertTrue(msg!.contains("44100"), msg!)
        XCTAssertNotNil(DemoFlow.micRefusal(sampleRate: 0, portType: "MicrophoneBuiltIn"))
    }

    func testMicRefusesOtherRoutes() {
        XCTAssertNotNil(DemoFlow.micRefusal(sampleRate: 48000, portType: "CarAudio"))
        XCTAssertNotNil(DemoFlow.micRefusal(sampleRate: 48000, portType: "none"))
    }

    func testBluetoothIsNamedBeforeTheRate() {
        XCTAssertTrue(DemoFlow.micRefusal(sampleRate: 16000.5, portType: "BluetoothHFP")!.contains("Bluetooth"))
    }

    func testMicMessageForReadbackFaults() {
        let bt = DemoFlow.micMessage(for: [CaptureFault(code: "route_port_type",
                                                        message: "input route BluetoothHFP (AirPods) is not a built-in, wired or USB mic")])
        XCTAssertTrue(bt.contains("Bluetooth"), bt)
        let missing = DemoFlow.micMessage(for: [CaptureFault(code: "selected_microphone_unavailable", message: "x")])
        XCTAssertTrue(missing.contains("not found"), missing)
        let other = DemoFlow.micMessage(for: [CaptureFault(code: "mode", message: "session mode X ≠ Y")])
        XCTAssertTrue(other.contains("session mode X ≠ Y"), other)
    }

    // MARK: Age

    func testParseAge() {
        XCTAssertEqual(DemoFlow.parseAge(" 21 ").age, 21)
        XCTAssertNil(DemoFlow.parseAge("21").message)
        XCTAssertNil(DemoFlow.parseAge("").age)
        XCTAssertNotNil(DemoFlow.parseAge("").message)
        XCTAssertNil(DemoFlow.parseAge("abc").age)
        XCTAssertNil(DemoFlow.parseAge("9").age)
        XCTAssertEqual(DemoFlow.parseAge("9").message, PulseCount.validateAge(9))
        XCTAssertEqual(DemoFlow.parseAge("100").age, 100)
        XCTAssertNil(DemoFlow.parseAge("101").age)
        XCTAssertNil(DemoFlow.parseAge("2.5").age)
    }

    // MARK: Rest and start

    func testCanStartWorkoutNeedsFiveUsableReadings() {
        XCTAssertFalse(DemoFlow.canStartWorkout(usableRestReadings: 0))
        XCTAssertFalse(DemoFlow.canStartWorkout(usableRestReadings: 4))
        XCTAssertTrue(DemoFlow.canStartWorkout(usableRestReadings: 5))
    }

    func testChainErrorMessagesArePlain() {
        XCTAssertTrue(DemoFlow.message(for: .tooFewBreathingRates(3)).contains("3"))
        XCTAssertTrue(DemoFlow.message(for: .tooFewRestWindows(2)).contains("2"))
        XCTAssertFalse(DemoFlow.message(for: .noRestMark).isEmpty)
    }

    func testClock() {
        XCTAssertEqual(DemoFlow.clock(0), "0:00")
        XCTAssertEqual(DemoFlow.clock(59.9), "0:59")
        XCTAssertEqual(DemoFlow.clock(180), "3:00")
        XCTAssertEqual(DemoFlow.clock(3725), "62:05")
        XCTAssertEqual(DemoFlow.clock(-3), "0:00")
        XCTAssertEqual(DemoFlow.clock(.nan), "0:00")
    }

    func testCountdownRoundsUp() {
        XCTAssertEqual(DemoFlow.countdown(restS: 180, elapsedS: 0), "3:00")
        XCTAssertEqual(DemoFlow.countdown(restS: 180, elapsedS: 0.2), "3:00")
        XCTAssertEqual(DemoFlow.countdown(restS: 60, elapsedS: 59.5), "0:01")
        XCTAssertEqual(DemoFlow.countdown(restS: 60, elapsedS: 75), "0:00")
    }

    // MARK: Live screen

    func testHRRText() {
        XCTAssertEqual(DemoFlow.hrrText(nil), "—")
        XCTAssertEqual(DemoFlow.hrrText(42.4), "42%")
        XCTAssertEqual(DemoFlow.hrrText(42.5), "43%")
        XCTAssertEqual(DemoFlow.hrrText(-3.2), "0%")          // clamped like the zone (fix round 1)
        XCTAssertEqual(DemoFlow.hrrText(29.6), "30%")
    }

    func testTimeInZoneCountsTheTrailingRunOfTheCurrentZone() {
        XCTAssertEqual(DemoFlow.timeInZone([]), 0)
        XCTAssertEqual(DemoFlow.timeInZone([nil, nil]), 0)
        XCTAssertEqual(DemoFlow.timeInZone([20, 45, 50, 55]), 15)
        XCTAssertEqual(DemoFlow.timeInZone([45, 50, nil, 55]), 15)      // a gap neither counts nor breaks the run
        XCTAssertEqual(DemoFlow.timeInZone([45, 70, 50]), 5)
        XCTAssertEqual(DemoFlow.timeInZone([45, 50, nil]), 10)          // the zone of the last reading
        XCTAssertEqual(DemoFlow.timeInZone([29.4, 29.6]), 5)            // 29% then 30%: a new zone
    }

    // MARK: Fix round 1

    func testMicCheckHoldsOnlyForTheCheckedMicrophone() {
        XCTAssertTrue(DemoFlow.micCheckHolds(checked: .iPhone, chosen: .iPhone))
        XCTAssertFalse(DemoFlow.micCheckHolds(checked: .iPhone, chosen: .earPods))
        XCTAssertFalse(DemoFlow.micCheckHolds(checked: nil, chosen: .iPhone))
    }

    func testBreathingHint() {
        // Sound on the meter, no usable reading after 30 s of rest.
        XCTAssertTrue(DemoFlow.showBreathingHint(restElapsedS: 30, usableRestReadings: 0, levelDbfs: -45))
        XCTAssertFalse(DemoFlow.showBreathingHint(restElapsedS: 29.9, usableRestReadings: 0, levelDbfs: -45))
        XCTAssertFalse(DemoFlow.showBreathingHint(restElapsedS: 60, usableRestReadings: 1, levelDbfs: -45))
        XCTAssertFalse(DemoFlow.showBreathingHint(restElapsedS: 60, usableRestReadings: 0, levelDbfs: -100))
    }

    // MARK: Files

    private func reading(_ w: Int, inputs: [Double]?, shown: Double?, br: Double = 18.5, masked: Bool = false) -> DemoReading {
        DemoReading(window: w, startS: Double(w) * 5, endS: Double(w) * 5 + 10, phase: .workout, masked: masked,
                    hand: HandMeasurements(breathsPerMin: br, modulationDb: 20.25, centroidHz: 700.125, highBandDbfs: -50.5),
                    inputs: inputs, rawHRR: inputs == nil ? nil : 31.5, shownHRR: shown)
    }

    func testLiveLogHeaderFollowsRulingR7() {
        let names = (1...14).map { "in\($0)" }
        XCTAssertEqual(DemoLiveLog.header(inputNames: names),
                       ["window", "end_s", "breaths_per_min", "modulation_db", "centroid_hz", "high_band_dbfs"]
                       + names + ["raw_hrr", "shown_hrr", "masked"])
    }

    func testLiveLogRowWritesEmptyCellsForMissingValues() {
        let row = DemoLiveLog.row(reading(3, inputs: nil, shown: nil, br: .nan, masked: true))
        XCTAssertEqual(row.count, 23)
        XCTAssertEqual(row[0], "3")
        XCTAssertEqual(row[1], "25.0")
        XCTAssertEqual(row[2], "")                     // NaN breathing rate
        XCTAssertEqual(row[3], "20.25")
        XCTAssertEqual(Array(row[6..<20]), Array(repeating: "", count: 14))
        XCTAssertEqual(row[20], "")
        XCTAssertEqual(row[21], "")
        XCTAssertEqual(row[22], "1")
    }

    func testLiveLogRowRoundTripsDoubles() {
        let x = (0..<14).map { Double($0) / 3 }
        let row = DemoLiveLog.row(reading(4, inputs: x, shown: 0.1 + 0.2))
        XCTAssertEqual(Array(row[6..<20]).map { Double($0)! }, x)
        XCTAssertEqual(row[20], "31.5")
        XCTAssertEqual(Double(row[21]), 0.1 + 0.2)
        XCTAssertEqual(row[22], "0")
    }

    func testDemoRecordJSON() throws {
        var rec = DemoRecord(setup: .quick, age: 21, counts: [18], restingHR: 72, modelSHA256: "abc", appBuild: "0.1.0 (1)")
        var obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertEqual(obj["schema"] as? Int, 1)
        XCTAssertEqual(obj["setup"] as? String, "quick")
        XCTAssertEqual(obj["rest_s"] as? Int, 60)
        XCTAssertEqual(obj["age"] as? Int, 21)
        XCTAssertEqual(obj["counts"] as? [Int], [18])
        XCTAssertEqual(obj["resting_hr"] as? Double, 72)
        XCTAssertEqual(obj["hr_max"] as? Double, 208 - 0.7 * 21)
        XCTAssertEqual(obj["model_sha256"] as? String, "abc")
        XCTAssertEqual(obj["app_build"] as? String, "0.1.0 (1)")
        XCTAssertTrue(obj["rating"] is NSNull)
        XCTAssertTrue(obj["pulse_check"] is NSNull)
        XCTAssertTrue(obj["anchor_error_ms"] is NSNull)
        XCTAssertEqual(Set(obj.keys), ["schema", "setup", "rest_s", "age", "counts", "resting_hr", "hr_max",
                                       "model_sha256", "app_build", "rating", "pulse_check", "anchor_error_ms",
                                       "counts_tapped", "ended_by", "ended_while_away"])

        XCTAssertEqual(obj["counts_tapped"] as? [Int], [0])               // not given: no taps
        XCTAssertTrue(obj["counts_tapped"] is [Int])

        rec.countsTapped = [19]
        rec.rating = 6; rec.pulseCheckCount = 30; rec.pulseCheckTapped = 28; rec.lastShownHRR = 50; rec.anchorErrorMs = 10.5
        obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertEqual(obj["rating"] as? Int, 6)
        XCTAssertEqual(obj["anchor_error_ms"] as? Double, 10.5)
        let pc = obj["pulse_check"] as! [String: Any]
        XCTAssertEqual(pc["count"] as? Int, 30)
        XCTAssertEqual(pc["tapped"] as? Int, 28)
        XCTAssertEqual(obj["counts_tapped"] as? [Int], [19])
        XCTAssertEqual(obj["counts"] as? [Int], [18])                     // counts stay the adjusted numbers
        XCTAssertEqual(obj["resting_hr"] as? Double, 72)                  // from counts only
        // The same whole number the live screen showed: 72 + 0.5 x (193.3 - 72) = 132.65 -> 133.
        XCTAssertEqual(pc["estimated_bpm"] as? Int, DemoFlow.estimatedBpm(shown: 50, restingHR: 72, age: 21))
        XCTAssertEqual(pc["estimated_bpm"] as? Int, 133)
    }

    func testDemoRecordWithoutCountOrAgeWritesNulls() throws {
        var rec = DemoRecord(setup: .full, age: nil, counts: [], restingHR: nil, modelSHA256: "abc", appBuild: "x")
        rec.pulseCheckCount = 25; rec.lastShownHRR = 40
        let obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertEqual(obj["rest_s"] as? Int, 180)
        XCTAssertTrue(obj["age"] is NSNull)
        XCTAssertTrue(obj["resting_hr"] is NSNull)
        XCTAssertTrue(obj["hr_max"] is NSNull)
        let pc = obj["pulse_check"] as! [String: Any]
        XCTAssertEqual(pc["count"] as? Int, 25)
        XCTAssertEqual(pc["tapped"] as? Int, 0)                           // entered without tapping
        XCTAssertTrue(pc["estimated_bpm"] is NSNull)
        XCTAssertEqual(obj["counts_tapped"] as? [Int], [])                // no counts
    }

    func testDemoRecordCountsTappedIsParallelToCounts() throws {
        var rec = DemoRecord(setup: .full, age: 30, counts: [17, 20, 18], restingHR: 72, modelSHA256: "a", appBuild: "x")
        rec.countsTapped = [17, 0]                                        // third round not tapped
        let obj = try JSONSerialization.jsonObject(with: rec.jsonData()) as! [String: Any]
        XCTAssertEqual(obj["counts_tapped"] as? [Int], [17, 0, 0])
    }

    func testBundleFileListIsRecursiveSortedAndSkipsTheChecksumList() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("derived"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["metadata.json", "events.csv", "derived/demo_live.csv", "checksums.sha256", ".hidden"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        XCTAssertEqual(try DemoLiveLog.bundleFiles(dir), ["derived/demo_live.csv", "events.csv", "metadata.json"])
    }

    // MARK: Session folders

    func testSessionRootIsCreatedAndExcludedFromBackup() throws {
        let docs = FileManager.default.temporaryDirectory.appendingPathComponent("demo-root-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: docs) }
        for (fake, name) in [(false, "sessions"), (true, "debug-fake")] {
            let root = try DemoFlow.sessionRoot(documents: docs, fake: fake)
            XCTAssertEqual(root.lastPathComponent, name)
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue)
            XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
    }

    func testSessionRootSetsTheFlagAgainWhenTheFolderIsRecreated() throws {
        let docs = FileManager.default.temporaryDirectory.appendingPathComponent("demo-root-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: docs) }
        let first = try DemoFlow.sessionRoot(documents: docs, fake: false)
        try FileManager.default.removeItem(at: first)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        XCTAssertNotEqual(try first.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let again = try DemoFlow.sessionRoot(documents: docs, fake: false)
        XCTAssertEqual(try again.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
}
