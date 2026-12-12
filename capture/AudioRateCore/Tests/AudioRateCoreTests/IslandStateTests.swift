import XCTest
@testable import AudioRateCore

final class IslandStateTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func reading(_ shown: Double?, phase: Phase = .workout, masked: Bool = false,
                         breaths: Double = 20) -> DemoReading {
        DemoReading(window: 40, startS: 200, endS: 210, phase: phase, masked: masked,
                    hand: HandMeasurements(breathsPerMin: breaths, modulationDb: 20, centroidHz: 700, highBandDbfs: -50),
                    inputs: nil, rawHRR: shown, shownHRR: shown)
    }

    private func workout(_ r: DemoReading?, hasHadReading: Bool = true, quick: Bool = false) -> IslandState {
        IslandMapping.state(phase: .workout, latest: r, hasHadReading: hasHadReading, restEnds: nil,
                            workoutStarted: t0, quickSetup: quick)
    }

    // MARK: State

    func testWorkoutReadingMapsZoneAndPercent() {
        // The rounded number decides the zone (R13): 29.6 shows 30, which is Light.
        let s = workout(reading(29.6))
        XCTAssertEqual(s.phase, .workout)
        XCTAssertEqual(s.percent, 30)
        XCTAssertEqual(s.zone, .light)
        XCTAssertFalse(s.likelyHarder)
        XCTAssertEqual(s.workoutStarted, t0)
        XCTAssertNil(s.restEnds)
    }

    func testLikelyHarderAt55() {
        XCTAssertFalse(workout(reading(54.4)).likelyHarder)
        XCTAssertTrue(workout(reading(54.5)).likelyHarder)        // shows 55
        XCTAssertTrue(workout(reading(55)).likelyHarder)
        XCTAssertEqual(workout(reading(55)).zone, .moderate)
    }

    func testZoneCutsFollowTheRoundedNumber() {
        // 39.5 shows 40, which is Moderate; 89.5 shows 90, which is Near maximal (R13).
        XCTAssertEqual(workout(reading(39.4)).percent, 39)
        XCTAssertEqual(workout(reading(39.4)).zone, .light)
        XCTAssertEqual(workout(reading(39.5)).percent, 40)
        XCTAssertEqual(workout(reading(39.5)).zone, .moderate)
        XCTAssertEqual(workout(reading(89.4)).percent, 89)
        XCTAssertEqual(workout(reading(89.4)).zone, .vigorous)
        XCTAssertEqual(workout(reading(89.5)).percent, 90)
        XCTAssertEqual(workout(reading(89.5)).zone, .nearMaximal)
    }

    func testAWorkoutWithOnlyEmptyReadingsIsNoReadingNotWaiting() {
        // The session's history counts every workout window, with or without a number. Once one exists the live
        // screen says "No reading" (DemoFlow.liveStatus); the activity says the same.
        let history: [Double?] = [nil, nil, nil]
        XCTAssertEqual(DemoFlow.liveStatus(current: nil, workoutReadings: history.count), .noReading)
        for r in [reading(nil), reading(52, masked: true), reading(52, breaths: .nan)] {
            let s = workout(r, hasHadReading: !history.isEmpty)
            XCTAssertEqual(s.phase, .workout)
            XCTAssertNil(s.percent)
            XCTAssertNil(s.zone)
            XCTAssertEqual(IslandMapping.face(s, stale: false).title, "No reading")
        }
        // And with no workout window yet, both wait.
        XCTAssertEqual(DemoFlow.liveStatus(current: nil, workoutReadings: 0), .waiting)
        XCTAssertEqual(workout(reading(nil), hasHadReading: false).phase, .waiting)
    }

    func testNoReadingHasNoNumber() {
        for r in [reading(52, masked: true), reading(52, breaths: .nan), reading(nil), reading(.nan), nil] {
            let s = workout(r)
            XCTAssertEqual(s.phase, .workout)
            XCTAssertNil(s.zone)
            XCTAssertNil(s.percent)
            XCTAssertFalse(s.likelyHarder)
            XCTAssertEqual(s.workoutStarted, t0)
        }
    }

    func testWaitingBeforeFirstReading() {
        // The last rest reading is still the latest one when the workout starts.
        let s = workout(reading(0, phase: .rest), hasHadReading: false)
        XCTAssertEqual(s.phase, .waiting)
        XCTAssertNil(s.zone)
        XCTAssertNil(s.percent)
        XCTAssertEqual(s.workoutStarted, t0)
        // Once a workout window exists, a missing reading is "no reading", not "waiting".
        XCTAssertEqual(workout(nil, hasHadReading: true).phase, .workout)
        // A caller that passes .waiting gets the same rule.
        let w = IslandMapping.state(phase: .waiting, latest: reading(41), hasHadReading: true, restEnds: nil,
                                    workoutStarted: t0, quickSetup: false)
        XCTAssertEqual(w.phase, .workout)
        XCTAssertEqual(w.percent, 41)
    }

    func testRestCarriesCountdownEnd() {
        let ends = t0.addingTimeInterval(60)
        let s = IslandMapping.state(phase: .rest, latest: reading(0, phase: .rest), hasHadReading: false,
                                    restEnds: ends, workoutStarted: nil, quickSetup: true)
        XCTAssertEqual(s.phase, .rest)
        XCTAssertEqual(s.restEnds, ends)
        XCTAssertNil(s.zone)
        XCTAssertNil(s.percent)
        XCTAssertNil(s.workoutStarted)
        XCTAssertTrue(s.quickSetup)
    }

    func testReadyHasNoNumbers() {
        // Even when handed a workout reading and both dates.
        let s = IslandMapping.state(phase: .ready, latest: reading(70), hasHadReading: true,
                                    restEnds: t0, workoutStarted: t0, quickSetup: false)
        XCTAssertEqual(s, IslandState(phase: .ready, zone: nil, percent: nil, likelyHarder: false, restEnds: nil,
                                      workoutStarted: nil, quickSetup: false))
    }

    func testStateSurvivesCoding() throws {
        let s = workout(reading(91.2), quick: true)
        XCTAssertEqual(s.zone, .nearMaximal)
        let back = try JSONDecoder().decode(IslandState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    // MARK: When to send

    func testAnUnchangedStateIsSentAgainOnlyAfterTenSeconds() {
        let a = workout(reading(52)), b = workout(reading(53))
        XCTAssertEqual(IslandMapping.staleAfterS, 20)
        XCTAssertEqual(IslandMapping.resendAfterS, 10)
        XCTAssertTrue(IslandMapping.shouldSend(a, last: nil, sinceLastS: 0))
        XCTAssertTrue(IslandMapping.shouldSend(b, last: a, sinceLastS: 1))
        XCTAssertFalse(IslandMapping.shouldSend(a, last: a, sinceLastS: 9.9))
        XCTAssertTrue(IslandMapping.shouldSend(a, last: a, sinceLastS: 10))
    }

    func testUpdatesAreAtLeastOneSecondApartUnlessThePhaseChanged() {
        // The debug -demoSpeed makes a reading every fraction of a second: the activity is not updated that often.
        let a = workout(reading(52)), b = workout(reading(53))
        XCTAssertEqual(IslandMapping.minGapS, 1)
        XCTAssertFalse(IslandMapping.shouldSend(b, last: a, sinceLastS: 0.2))
        XCTAssertFalse(IslandMapping.shouldSend(b, last: a, sinceLastS: 0.99))
        XCTAssertTrue(IslandMapping.shouldSend(b, last: a, sinceLastS: 1))
        // A reading that comes and goes inside the workout is the same phase.
        XCTAssertFalse(IslandMapping.shouldSend(workout(reading(nil)), last: a, sinceLastS: 0.2))
        // A phase change goes out at once.
        let ready = IslandMapping.state(phase: .ready, latest: nil, hasHadReading: false, restEnds: nil,
                                        workoutStarted: nil, quickSetup: false)
        let waiting = workout(nil, hasHadReading: false)
        XCTAssertTrue(IslandMapping.shouldSend(waiting, last: ready, sinceLastS: 0))
        XCTAssertTrue(IslandMapping.shouldSend(a, last: waiting, sinceLastS: 0.2))
        // The first state always goes out.
        XCTAssertTrue(IslandMapping.shouldSend(a, last: nil, sinceLastS: 0))
    }

    // MARK: What each presentation says

    func testFaceOfAWorkoutReading() {
        let f = IslandMapping.face(workout(reading(52), quick: true), stale: false)
        XCTAssertEqual(f.title, "Moderate")
        XCTAssertEqual(f.short, "Moderate")
        XCTAssertEqual(f.value, "52%")
        XCTAssertEqual(f.number, "52")
        XCTAssertEqual(f.zone, .moderate)
        XCTAssertEqual(f.clock, .elapsed(since: t0))
        XCTAssertFalse(f.likelyHarder)
        XCTAssertNil(f.harder)
        XCTAssertTrue(f.quickSetup)
        XCTAssertTrue(f.isEstimate)
        XCTAssertEqual(f.compact, "Moderate")
        // The number is shown once; beside or under it, what it is.
        XCTAssertEqual(f.caption, "of reserve · estimate")
        XCTAssertEqual(f.detail, "of heart-rate reserve")
        XCTAssertEqual(f.footnote, "Estimate from breathing · Quick setup")
        XCTAssertEqual(IslandMapping.face(workout(reading(52)), stale: false).footnote, "Estimate from breathing")
        // The last zone's short name fits the compact view.
        let top = IslandMapping.face(workout(reading(95)), stale: false)
        XCTAssertEqual(top.title, "Near maximal")
        XCTAssertEqual(top.short, "Near max")
        XCTAssertEqual(top.compact, "Near max")
        XCTAssertTrue(top.likelyHarder)
    }

    func testTheCeilingMarkerUsesTheLiveScreensWordsAndSymbol() {
        XCTAssertEqual(IslandFace.harderText, "Likely harder than shown")
        XCTAssertEqual(IslandFace.harderSymbol, "exclamationmark.triangle.fill")
        XCTAssertNil(IslandMapping.face(workout(reading(54.4)), stale: false).harder)
        XCTAssertEqual(IslandMapping.face(workout(reading(54.5)), stale: false).harder, "Likely harder than shown")
        XCTAssertEqual(IslandMapping.face(workout(reading(95)), stale: false).harder, "Likely harder than shown")
        // Never without a current number.
        XCTAssertNil(IslandMapping.face(workout(reading(95, masked: true)), stale: false).harder)
        XCTAssertNil(IslandMapping.face(workout(reading(95)), stale: true).harder)
    }

    func testFaceWithoutAReading() {
        let none = IslandMapping.face(workout(reading(52, masked: true)), stale: false)
        XCTAssertEqual(none.title, "No reading")
        XCTAssertEqual(none.short, "No reading")
        XCTAssertEqual(none.value, "—")
        XCTAssertEqual(none.number, "—")
        XCTAssertNil(none.zone)
        XCTAssertEqual(none.clock, .elapsed(since: t0))
        XCTAssertFalse(none.isEstimate)
        // "No reading" does not fit beside the camera: a shorter word there, and a dash for the number.
        XCTAssertEqual(none.compact, "No data")
        XCTAssertNil(none.caption)
        XCTAssertEqual(none.detail, "No reading")
        XCTAssertNil(none.footnote)
        XCTAssertNil(none.harder)

        let waiting = IslandMapping.face(workout(nil, hasHadReading: false), stale: false)
        XCTAssertEqual(waiting.title, "Waiting for the first reading")
        XCTAssertEqual(waiting.short, "Waiting")
        XCTAssertEqual(waiting.value, "—")
        XCTAssertEqual(waiting.clock, .elapsed(since: t0))
        XCTAssertEqual(waiting.compact, "Waiting")
        XCTAssertNil(waiting.caption)
        XCTAssertEqual(waiting.detail, "Waiting for the first reading")
        // Quick setup is still said when there is no number.
        XCTAssertEqual(IslandMapping.face(workout(nil, hasHadReading: false, quick: true), stale: false).footnote,
                       "Quick setup")
    }

    func testRestWithoutAnEndHasNoClock() {
        let rest = IslandMapping.face(IslandMapping.state(phase: .rest, latest: nil, hasHadReading: false,
                                                          restEnds: nil, workoutStarted: nil, quickSetup: false),
                                      stale: false)
        XCTAssertEqual(rest.title, "Sit still and breathe")
        XCTAssertEqual(rest.clock, .none)
        XCTAssertNil(rest.value)
        XCTAssertNil(rest.number)
        XCTAssertNil(rest.caption)
    }

    func testFaceOfRestAndReady() {
        let ends = t0.addingTimeInterval(60)
        let rest = IslandMapping.face(IslandMapping.state(phase: .rest, latest: nil, hasHadReading: false, restEnds: ends,
                                                          workoutStarted: nil, quickSetup: false), stale: false)
        XCTAssertEqual(rest.title, "Sit still and breathe")
        XCTAssertEqual(rest.short, "Rest")
        XCTAssertNil(rest.value)
        XCTAssertNil(rest.number)
        XCTAssertEqual(rest.clock, .countdown(to: ends))
        XCTAssertEqual(rest.compact, "Rest")
        XCTAssertNil(rest.caption)
        XCTAssertEqual(rest.detail, "Sit still and breathe")

        let ready = IslandMapping.face(IslandMapping.state(phase: .ready, latest: nil, hasHadReading: false,
                                                           restEnds: nil, workoutStarted: nil, quickSetup: false),
                                       stale: false)
        XCTAssertEqual(ready.title, "Ready when you are")
        XCTAssertEqual(ready.short, "Ready")
        XCTAssertNil(ready.value)
        XCTAssertNil(ready.number)
        XCTAssertEqual(ready.clock, .none)
        XCTAssertEqual(ready.compact, "Ready")
        XCTAssertNil(ready.caption)
        XCTAssertNil(ready.footnote)
    }

    func testAStaleFaceNeverShowsANumberOrAClock() {
        let ends = t0.addingTimeInterval(60)
        let states = [
            workout(reading(52), quick: true), workout(reading(95)), workout(nil, hasHadReading: false),
            IslandMapping.state(phase: .rest, latest: nil, hasHadReading: false, restEnds: ends, workoutStarted: nil,
                                quickSetup: false),
            IslandMapping.state(phase: .ready, latest: nil, hasHadReading: false, restEnds: nil, workoutStarted: nil,
                                quickSetup: false),
        ]
        for s in states {
            let f = IslandMapping.face(s, stale: true)
            XCTAssertEqual(f.title, "No recent reading")
            XCTAssertEqual(f.short, "No recent")
            XCTAssertEqual(f.compact, "Stale")
            XCTAssertFalse(f.compact.contains { $0.isNumber })
            XCTAssertEqual(f.detail, "No recent reading")
            XCTAssertNil(f.caption)
            XCTAssertNil(f.harder)
            XCTAssertEqual(f.value, "—")
            XCTAssertEqual(f.number, "—")
            XCTAssertNil(f.zone)
            XCTAssertEqual(f.clock, .none)
            XCTAssertFalse(f.likelyHarder)
            XCTAssertFalse(f.isEstimate)
        }
    }
}
