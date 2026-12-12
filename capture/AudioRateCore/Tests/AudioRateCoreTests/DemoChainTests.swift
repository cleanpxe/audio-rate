import XCTest
@testable import AudioRateCore

final class DemoChainTests: XCTestCase {
    private static let rate = 16000

    /// One tree on input 14 (seconds since the exercise start): 50 up to 12.5 s, 80 after.
    private static func stubModel() throws -> TreeModel {
        let obj: [String: Any] = [
            "schema": 1,
            "inputs": (0..<14).map { "x\($0)" },
            "impute": [Double](repeating: 0, count: 14),
            "baseline": 0.0,
            "trees": [[["f": 13, "t": 12.5, "l": 1, "r": 2], ["v": 50.0], ["v": 80.0]]],
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stub-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try TreeModel.load(from: url)
    }

    private static let breathingBlock = HandFeaturesTests.synthetic(fb: 0.4, rate: rate)

    /// `seconds` of the Task 4 synthetic breathing signal (10 s blocks back to back), optionally scaled.
    private static func breathing(_ seconds: Int, gain: Int16 = 1) -> [Int16] {
        let n = seconds * rate
        return (0..<n).map { breathingBlock[$0 % breathingBlock.count] * gain }
    }

    private static func silence(_ seconds: Int) -> [Int16] { [Int16](repeating: 0, count: seconds * rate) }

    /// Appends in 4096-sample buffers, as the microphone tap delivers them.
    @discardableResult
    private static func feed(_ chain: DemoChain, _ samples: [Int16]) throws -> [DemoReading] {
        var out: [DemoReading] = []
        var i = 0
        while i < samples.count {
            let j = min(i + 4096, samples.count)
            out += try chain.append(Array(samples[i..<j]))
            i = j
        }
        return out
    }

    private func restedChain(restS: Int = 60) throws -> DemoChain {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(restS))
        try chain.startWorkout()
        return chain
    }

    func testEmitsOneReadingPerFiveSeconds() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        let out = try Self.feed(chain, Self.breathing(60))
        XCTAssertEqual(out.count, 11)
        XCTAssertEqual(out.map(\.endS), stride(from: 10.0, through: 60.0, by: 5.0).map { $0 })
        XCTAssertEqual(out.map(\.window), Array(0..<11))
        XCTAssertEqual(chain.readings, out)
        XCTAssertEqual(chain.elapsedS, 60)
        XCTAssertTrue(out.allSatisfy { $0.phase == .beforeRest && $0.inputs == nil && $0.shownHRR == nil })
    }

    func testRestIsShownAsZeroAndWorkoutIsFiltered() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        chain.mark("rest_start")
        let rest = try Self.feed(chain, Self.breathing(60))
        XCTAssertTrue(rest.allSatisfy { $0.phase == .rest && $0.shownHRR == 0 && $0.inputs == nil })
        try chain.startWorkout()
        // The history gains inputs and the tree's value once the reference is fixed; what was shown is unchanged.
        XCTAssertTrue(chain.readings.allSatisfy { $0.inputs?.count == 14 && $0.rawHRR != nil && $0.shownHRR == 0 })
        let work = try Self.feed(chain, Self.breathing(30))
        XCTAssertEqual(work.first?.startS, 55)                       // straddles the start: neither rest nor workout
        XCTAssertNil(work[0].shownHRR)
        let w = Array(work.dropFirst())
        XCTAssertTrue(w.allSatisfy { $0.phase == .workout })
        XCTAssertEqual(w[0].inputs?[13], 10)
        XCTAssertEqual(w[0].rawHRR, 50)
        XCTAssertEqual(w[0].shownHRR, 50)                            // the filter starts from the raw value
        XCTAssertEqual(w[1].rawHRR, 80)
        XCTAssertEqual(try XCTUnwrap(w[1].shownHRR), 50 + (1 - exp(-5.0 / 20)) * 30, accuracy: 1e-12)
    }

    func testStartWorkoutNeedsFiveBreathingReadings() throws {
        let short = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        short.mark("rest_start")
        try Self.feed(short, Self.breathing(20))
        XCTAssertThrowsError(try short.startWorkout()) { XCTAssertEqual($0 as? DemoChainError, .tooFewRestWindows(3)) }

        let silent = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        silent.mark("rest_start")
        try Self.feed(silent, Self.silence(60))
        XCTAssertEqual(silent.usableRestReadings, 0)
        XCTAssertThrowsError(try silent.startWorkout()) { XCTAssertEqual($0 as? DemoChainError, .tooFewBreathingRates(0)) }

        let none = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        try Self.feed(none, Self.breathing(60))
        XCTAssertThrowsError(try none.startWorkout()) { XCTAssertEqual($0 as? DemoChainError, .noRestMark) }

        // A refused start leaves the chain as it was: no inputs, no exercise start.
        let after = try Self.feed(short, Self.breathing(10))
        XCTAssertTrue(after.allSatisfy { $0.phase == .rest && $0.inputs == nil })
        XCTAssertNoThrow(try short.startWorkout())
    }

    func testRestReferenceUsesLast180Seconds() throws {
        func run(loudFirst120: Bool) throws -> DemoChain {
            let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
            chain.mark("rest_start")
            try Self.feed(chain, loudFirst120 ? Self.breathing(120, gain: 4) : Self.breathing(120))
            try Self.feed(chain, Self.breathing(180))
            XCTAssertEqual(chain.usableRestReadings, 35)              // starts 120 … 290
            try chain.startWorkout()
            return chain
        }
        let loud = try run(loudFirst120: true), plain = try run(loudFirst120: false)
        let ref = try XCTUnwrap(loud.restReference)
        XCTAssertEqual(ref, try XCTUnwrap(plain.restReference))
        XCTAssertNotEqual(loud.readings[0].hand.highBandDbfs, plain.readings[0].hand.highBandDbfs)
        let used = loud.readings.filter { $0.startS >= 120 && $0.endS <= 300 }.map(\.hand)
        XCTAssertEqual(used.count, 35)
        func median(_ a: [Double]) -> Double {
            let s = a.sorted(); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        XCTAssertEqual(ref[0], median(used.map(\.breathsPerMin)))
        XCTAssertEqual(ref[3], median(used.map(\.highBandDbfs)))
    }

    func testSixtySecondRestIsEnough() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(60))
        XCTAssertEqual(chain.usableRestReadings, 11)                  // all of it: starts 0 … 50
        XCTAssertNoThrow(try chain.startWorkout())
        XCTAssertEqual(chain.restWindowIndices, Array(0..<11))
    }

    // MARK: - rest_end (the rest reference ends when the timed rest ends)
    // The same window sets are asserted in demo/test_score_bundle.py (RestEndTests): [0, 60] = windows 0…10,
    // [40, 100] = 8…18, [60, 120] = 12…22, and a 20 s rest refused with 3 windows.

    /// `seconds` of the synthetic signal modulated at 0.3 Hz (18 /min) instead of 0.4 Hz (24 /min).
    private static let slowBlock = HandFeaturesTests.synthetic(fb: 0.3, rate: rate)
    private static func slowBreathing(_ seconds: Int) -> [Int16] {
        (0..<(seconds * rate)).map { slowBlock[$0 % slowBlock.count] }
    }

    private func chain60() throws -> DemoChain {
        try DemoChain(sampleRate: Self.rate, model: Self.stubModel(), restReferenceS: 60)
    }

    func testRestReferenceEndsAtRestEnd() throws {
        let marked = try chain60()
        marked.mark("rest_start")
        try Self.feed(marked, Self.breathing(60))
        marked.mark("rest_end")                                       // t = 60
        try Self.feed(marked, Self.slowBreathing(40))
        try marked.startWorkout()                                     // t = 100
        XCTAssertEqual(marked.restWindowIndices, Array(0...10))       // inside [0, 60]

        let early = try chain60()                                     // the workout starts at 60, no later audio
        early.mark("rest_start")
        try Self.feed(early, Self.breathing(60))
        try early.startWorkout()
        XCTAssertEqual(try XCTUnwrap(marked.restReference), try XCTUnwrap(early.restReference))

        let unmarked = try chain60()                                  // same audio, no mark: the later 40 s count
        unmarked.mark("rest_start")
        try Self.feed(unmarked, Self.breathing(60))
        try Self.feed(unmarked, Self.slowBreathing(40))
        try unmarked.startWorkout()
        XCTAssertNotEqual(try XCTUnwrap(unmarked.restReference), try XCTUnwrap(marked.restReference))
        // rest_end masks nothing, and the windows after it are still rest (shown 0).
        XCTAssertFalse(marked.readings.contains(where: \.masked))
        XCTAssertTrue(marked.readings.filter { $0.startS >= 60 && $0.endS <= 100 }.allSatisfy { $0.phase == .rest && $0.shownHRR == 0 })
    }

    func testNoRestEndKeepsOldRule() throws {
        let chain = try chain60()
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(60))
        try Self.feed(chain, Self.slowBreathing(40))
        try chain.startWorkout()
        XCTAssertEqual(chain.restWindowIndices, Array(8...18))        // inside [40, 100]
    }

    func testLastRestEndWins() throws {
        let chain = try chain60()
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(60))
        chain.mark("rest_end")                                        // t = 60
        chain.restExtended()
        try Self.feed(chain, Self.breathing(60))
        chain.mark("rest_end")                                        // t = 120
        try Self.feed(chain, Self.breathing(10))
        try chain.startWorkout()                                      // t = 130
        XCTAssertEqual(chain.restWindowIndices, Array(12...22))       // inside [60, 120]
    }

    // MARK: Count rounds stay out of the rest reference (R17). A count round is [t, t + 15] for each pulse_count at t;
    // a window overlapping one (start < t + 15 and end > t) is never a reference window. Same numbers as
    // demo.test_score_bundle.CountRoundTests.

    /// Full setup, *Rest one more minute* after the counts: the 180 s reference [100, 280] reaches back across the
    /// rounds at 190 and 210, and the windows overlapping [190, 205] or [210, 225] (37...44) are left out.
    func testCountRoundsInsideTheReferenceAreExcluded() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())   // 180 s reference
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(180))
        chain.mark("rest_end")                                        // t = 180
        try Self.feed(chain, Self.breathing(10))
        chain.mark("pulse_count")                                     // t = 190
        try Self.feed(chain, Self.breathing(20))
        chain.mark("pulse_count")                                     // t = 210
        try Self.feed(chain, Self.breathing(10))
        chain.restExtended()                                          // t = 220
        try Self.feed(chain, Self.breathing(60))
        chain.mark("rest_end")                                        // t = 280
        XCTAssertEqual(chain.usableRestReadings, 27)                  // the same reduced set
        try Self.feed(chain, Self.breathing(10))
        try chain.startWorkout()                                      // t = 290
        XCTAssertEqual(chain.restWindowIndices, Array(20...36) + Array(45...54))
        XCTAssertEqual(chain.usableRestReadings, 27)
        // Left out of the reference only: the excluded windows are not masked and still show a reading (rest: 0).
        let excluded = chain.readings.filter { (37...44).contains($0.window) }
        XCTAssertEqual(excluded.count, 8)
        XCTAssertTrue(excluded.allSatisfy { !$0.masked && $0.phase == .rest && $0.shownHRR == 0 && $0.rawHRR != nil })
        XCTAssertFalse(chain.readings.contains(where: \.masked))
    }

    /// *Rest one more minute* while it runs (quick setup, 60 s reference): the trailing interval that
    /// `usableRestReadings` counts leaves out the windows overlapping the count round [70, 85] (13...16), and the
    /// round drops out of the count once the interval has moved past it.
    func testUsableReadingsDuringExtendedRestSkipACountRound() throws {
        let chain = try chain60()
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(60))
        chain.mark("rest_end")                                        // t = 60
        try Self.feed(chain, Self.breathing(10))
        chain.mark("pulse_count")                                     // t = 70
        try Self.feed(chain, Self.breathing(20))
        XCTAssertEqual(chain.usableRestReadings, 11)                  // frozen at rest_end: [0, 60]
        chain.restExtended()                                          // t = 90
        XCTAssertEqual(chain.usableRestReadings, 7)                   // trailing [30, 90]: 6...16 less 13...16
        try Self.feed(chain, Self.breathing(30))
        XCTAssertEqual(chain.usableRestReadings, 7)                   // t = 120, [60, 120]: 12...22 less 13...16
        try Self.feed(chain, Self.breathing(10))
        XCTAssertEqual(chain.usableRestReadings, 8)                   // t = 130, [70, 130]: 14...24 less 14...16
        try Self.feed(chain, Self.breathing(20))
        XCTAssertEqual(chain.usableRestReadings, 11)                  // t = 150, [90, 150]: 18...28, past the round
        chain.mark("rest_end")                                        // t = 150
        try Self.feed(chain, Self.breathing(10))
        XCTAssertEqual(chain.usableRestReadings, 11)                  // frozen again
        try chain.startWorkout()                                      // t = 160
        XCTAssertEqual(chain.restWindowIndices, Array(18...28))
    }

    func testCountRoundLengthIsTheCountInterval() {
        XCTAssertEqual(DemoChain.countRoundS, DemoFlow.countIntervalS)
        XCTAssertEqual(DemoChain.countRoundS, 15)                     // demo/score_bundle.py COUNT_ROUND_S
    }

    /// The normal case: the counts come after the last rest_end, so the reference [0, 180] does not reach them.
    func testCountRoundsAfterTheLastRestEndChangeNothing() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(180))
        chain.mark("rest_end")                                        // t = 180
        try Self.feed(chain, Self.breathing(10))
        chain.mark("pulse_count")                                     // t = 190
        try Self.feed(chain, Self.breathing(20))
        chain.mark("pulse_count")                                     // t = 210
        try Self.feed(chain, Self.breathing(80))
        try chain.startWorkout()                                      // t = 290
        XCTAssertEqual(chain.restWindowIndices, Array(0...34))        // inside [0, 180]
    }

    /// No pulse_count at all: the same reference as before the rule.
    func testNoCountRoundsKeepTheReference() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(180))
        chain.mark("rest_end")                                        // t = 180
        try Self.feed(chain, Self.breathing(40))
        chain.restExtended()                                          // t = 220
        try Self.feed(chain, Self.breathing(60))
        chain.mark("rest_end")                                        // t = 280
        try Self.feed(chain, Self.breathing(10))
        try chain.startWorkout()                                      // t = 290
        XCTAssertEqual(chain.restWindowIndices, Array(20...54))       // inside [100, 280]
    }

    func testRestEndBeforeTheRestIsIgnored() throws {
        let chain = try chain60()
        chain.mark("rest_end")                                        // t = 0, before rest_start
        try Self.feed(chain, Self.breathing(5))
        chain.mark("rest_start")                                      // t = 5
        try Self.feed(chain, Self.breathing(95))
        try chain.startWorkout()                                      // t = 100
        XCTAssertEqual(chain.restWindowIndices, Array(8...18))        // inside [40, 100], as without the mark
    }

    func testUsableReadingsFreezeAfterRestEnd() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())   // 180 s reference
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(30))
        XCTAssertEqual(chain.usableRestReadings, 5)                   // trailing: starts 0 … 20
        chain.mark("rest_end")                                        // t = 30
        try Self.feed(chain, Self.breathing(30))                      // counts and Ready screens
        XCTAssertEqual(chain.usableRestReadings, 5)                   // frozen at rest_end
        chain.restExtended()                                          // "Rest one more minute"
        XCTAssertEqual(chain.usableRestReadings, 11)                  // trailing again: starts 0 … 50
        try Self.feed(chain, Self.breathing(10))
        XCTAssertEqual(chain.usableRestReadings, 13)
        chain.mark("rest_end")                                        // t = 70
        try Self.feed(chain, Self.breathing(20))
        XCTAssertEqual(chain.usableRestReadings, 13)                  // frozen again
        try chain.startWorkout()
        XCTAssertEqual(chain.restWindowIndices, Array(0...12))
        XCTAssertEqual(chain.usableRestReadings, 13)
    }

    func testTooFewReadingsBeforeRestEndRefusesStart() throws {
        let chain = try chain60()
        chain.mark("rest_start")
        try Self.feed(chain, Self.breathing(20))
        chain.mark("rest_end")                                        // t = 20
        try Self.feed(chain, Self.breathing(60))                      // good audio after the timed rest
        XCTAssertEqual(chain.usableRestReadings, 3)
        XCTAssertThrowsError(try chain.startWorkout()) { XCTAssertEqual($0 as? DemoChainError, .tooFewRestWindows(3)) }
        XCTAssertNil(chain.exerciseStartS)
    }

    func testSpeechMasksFollowingWindows() throws {
        let chain = try restedChain()
        try Self.feed(chain, Self.breathing(60))                      // to 120 s
        chain.mark("speech")                                          // t = 120
        let out = try Self.feed(chain, Self.breathing(60))
        // A window is masked when it overlaps [t - 5, t + 15); the one ending at t was emitted before the mark.
        XCTAssertEqual(out.filter(\.masked).map(\.startS), [115, 120, 125, 130])
        XCTAssertTrue(out.filter(\.masked).allSatisfy { $0.shownHRR == nil && $0.rawHRR != nil })
        XCTAssertFalse(chain.readings.first { $0.startS == 110 }!.masked)
        // The filter skips the masked windows: its next step spans 25 s.
        let prev = try XCTUnwrap(chain.readings.first { $0.startS == 110 }?.shownHRR)
        let next = try XCTUnwrap(out.first { $0.startS == 135 })
        XCTAssertEqual(try XCTUnwrap(next.shownHRR), prev + (1 - exp(-25.0 / 20)) * (next.rawHRR! - prev), accuracy: 1e-12)
    }

    func testPulseCountDoesNotMask() throws {
        let chain = try restedChain()
        try Self.feed(chain, Self.breathing(60))
        chain.mark("pulse_count")
        try Self.feed(chain, Self.breathing(60))
        XCTAssertFalse(chain.readings.contains(where: \.masked))
    }

    func testTwoHourSessionCapsElapsed() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        let m = try HandFeatures.extract(pcm: Self.breathingBlock, sampleRate: Self.rate)
        chain.mark("rest_start")
        let t0 = Date()
        for _ in 0..<11 { chain.push(m) }                            // 60 s of rest
        try chain.startWorkout()
        var last: DemoReading?
        for k in 11..<1440 {
            let v = HandMeasurements(breathsPerMin: m.breathsPerMin + Double(k % 7), modulationDb: m.modulationDb,
                                     centroidHz: m.centroidHz + Double(k % 11), highBandDbfs: m.highBandDbfs - Double(k % 5))
            last = chain.push(v)
        }
        let took = Date().timeIntervalSince(t0)
        print("DemoChain: 1440 pushes in \(String(format: "%.3f", took)) s")
        XCTAssertLessThan(took, 5)
        XCTAssertEqual(chain.readings.count, 1440)
        XCTAssertEqual(chain.readings.first { $0.endS == 3060 }?.inputs?[13], 3000)
        XCTAssertEqual(last?.inputs?[13], 3600)
        XCTAssertEqual(last?.endS, 7205)
    }

    func testMarkIgnoresUnknownAndWarmupLabels() throws {
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        try Self.feed(chain, Self.breathing(30))
        for label in ["warmup_start", "clap", "stage_1_start", "Rest_Start", ""] {
            XCTAssertFalse(chain.markIfAccepted(label), label)
        }
        XCTAssertTrue(chain.marks.isEmpty)
        XCTAssertNil(chain.exerciseStartS)
        XCTAssertNil(chain.restReference)
        for label in ["rest_start", "speech", "note", "pulse_count", "rest_end"] { XCTAssertTrue(chain.markIfAccepted(label), label) }
        XCTAssertEqual(chain.marks.map(\.label), ["rest_start", "speech", "note", "pulse_count", "rest_end"])
        XCTAssertTrue(chain.marks.allSatisfy { $0.t == 30 })
    }

    func testFailedMeasurementEmitsNoReadingAndMovesOn() throws {
        struct Boom: Error {}
        let chain = try DemoChain(sampleRate: Self.rate, model: Self.stubModel())
        var calls = 0
        chain.measure = { pcm, rate in
            calls += 1
            if calls == 2 { throw Boom() }
            return try HandFeatures.extract(pcm: pcm, sampleRate: rate)
        }
        let out = try chain.append(Self.breathing(25))                // windows ending 10, 15, 20, 25 in one call
        XCTAssertEqual(out.map(\.endS), [10, 15, 20, 25])
        XCTAssertEqual(calls, 4)                                      // the failed window is not retried
        XCTAssertTrue(out[1].hand.breathsPerMin.isNaN && out[1].hand.modulationDb.isNaN
                      && out[1].hand.centroidHz.isNaN && out[1].hand.highBandDbfs.isNaN)
        XCTAssertTrue(out[0].hand.breathsPerMin.isFinite && out[2].hand.breathsPerMin.isFinite)
        // (DemoReading's == treats NaN as unequal, so compare the windows, not the values.)
        XCTAssertEqual(chain.readings.map(\.window), out.map(\.window))
        XCTAssertNil(out[1].shownHRR)
    }

    // MARK: - Real bundle parity (participant data; skipped unless the env vars are set)

    func testBundleParity() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["AUDIORATE_DEMO_BUNDLE"], let ref = env["AUDIORATE_DEMO_REF"],
              let modelPath = env["AUDIORATE_MODEL_JSON"] else {
            throw XCTSkip("AUDIORATE_DEMO_BUNDLE / AUDIORATE_DEMO_REF / AUDIORATE_MODEL_JSON not set")
        }
        let model = try TreeModel.load(from: URL(fileURLWithPath: modelPath))
        let refURL = URL(fileURLWithPath: ref)
        let marksJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: refURL.appendingPathComponent("marks.json"))) as? [[Any]])
        let marks = try marksJSON.map { (t: try XCTUnwrap(($0[0] as? NSNumber)?.doubleValue), label: try XCTUnwrap($0[1] as? String)) }
            .sorted { $0.t < $1.t }

        // Reference table.
        let text = try String(contentsOfFile: refURL.appendingPathComponent("windows.csv").path, encoding: .utf8)
        var lines = text.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        let header = lines.removeFirst()
        func col(_ name: String) throws -> Int { try XCTUnwrap(header.firstIndex(of: name), name) }
        func value(_ s: String) -> Double? { Double(s).flatMap { $0.isNaN ? nil : $0 } }
        let iStart = try col("start"), iMasked = try col("masked"), iRest = try col("rest_window"), iShown = try col("shown_hrr")
        let iRaw = try col("raw_hrr"), iInputs = try col("bpm")

        // Replay: audio in 4096-sample buffers, each mark delivered when the audio reaches its time.
        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: bundle).appendingPathComponent("audio_A.wav"))
        defer { try? fh.close() }
        let (rate, dataOffset, dataBytes) = try HandFeaturesTests.wavLayout(fh)
        let total = Int(dataBytes / 2)
        // AUDIORATE_DEMO_REST_S (optional, default 180) must match the scorer's --rest-s for this reference.
        let restS = env["AUDIORATE_DEMO_REST_S"].flatMap(Double.init) ?? 180
        let chain = try DemoChain(sampleRate: rate, model: model, restReferenceS: restS)
        try fh.seek(toOffset: dataOffset)
        var pos = 0, nextMark = 0
        while pos < total {
            while nextMark < marks.count, Int((marks[nextMark].t * Double(rate)).rounded(.up)) <= pos {
                try chain.receive(marks[nextMark].label, at: marks[nextMark].t)
                nextMark += 1
            }
            let markAt = nextMark < marks.count ? Int((marks[nextMark].t * Double(rate)).rounded(.up)) : Int.max
            let n = min(4096, total - pos, max(markAt - pos, 1))
            let data = try XCTUnwrap(try fh.read(upToCount: n * 2))
            XCTAssertEqual(data.count, n * 2)
            _ = try chain.append(data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) })
            pos += n
        }
        while nextMark < marks.count { try chain.receive(marks[nextMark].label, at: marks[nextMark].t); nextMark += 1 }

        XCTAssertEqual(chain.readings.count, lines.count)
        guard chain.readings.count >= lines.count else { return }
        let ex0 = try XCTUnwrap(chain.exerciseStartS)
        XCTAssertEqual(ex0, marks.filter { $0.label == "warmup_start" }.map(\.t).max())
        let refRest = lines.indices.filter { lines[$0][iRest] == "1" }
        XCTAssertEqual(chain.restWindowIndices, refRest)

        var worstInput = 0.0, worstRaw = 0.0, inputCells = 0
        var work = 0, workAgree = 0, far = 0, farAgree = 0, maskDiffer = 0, worstFar = 0.0, missSameMask = 0
        for (k, row) in lines.enumerated() {
            let r = chain.readings[k]
            XCTAssertEqual(r.startS, try XCTUnwrap(Double(row[iStart])))
            let x = try XCTUnwrap(r.inputs)
            for j in 0..<14 {
                let want = value(row[iInputs + j]), got = x[j]
                inputCells += 1
                if let want { worstInput = max(worstInput, got.isNaN ? .infinity : abs(got - want)) }
                else if !got.isNaN { worstInput = .infinity }
            }
            worstRaw = max(worstRaw, abs(try XCTUnwrap(r.rawHRR) - (try XCTUnwrap(value(row[iRaw])))))
            if (row[iMasked] == "1") != r.masked { maskDiffer += 1 }
            guard r.startS >= ex0 else { continue }
            let want = value(row[iShown]), got = r.shownHRR
            let agree: Bool
            switch (want, got) {
            case (nil, nil): agree = true
            case let (a?, b?): agree = abs(a - b) <= 0.5
            default: agree = false
            }
            work += 1
            if agree { workAgree += 1 } else if (row[iMasked] == "1") == r.masked {
                missSameMask += 1
                let last = marks.last { $0.t <= r.endS + 5 }
                print("MISS window \(k) start \(r.startS) want \(want.map { String($0) } ?? "nil") got \(got.map { String($0) } ?? "nil") masked \(r.masked) last mark \(last?.label ?? "-") at \(last?.t ?? -1)")
            }
            // Excluded: windows that overlap a mark's mask reach or start within 60 s after it.
            let nearMark = marks.contains { r.endS > $0.t - 5 && r.startS <= $0.t + 60 }
            if !nearMark {
                far += 1; if agree { farAgree += 1 }
                if let a = want, let b = got { worstFar = max(worstFar, abs(a - b)) }
            }
        }
        func pct(_ a: Int, _ b: Int) -> String { String(format: "%.2f", 100 * Double(a) / Double(max(b, 1))) }
        print("""
            DemoChain bundle parity (rest reference \(restS) s): \(lines.count) windows, \(inputCells) input cells, inputs max abs error \(worstInput), \
            raw max abs error \(worstRaw); rest windows \(refRest.count) (identical set); masked flag differs in \(maskDiffer) windows; \
            shown %HRR within 0.5: \(farAgree)/\(far) (\(pct(farAgree, far)) %) of workout windows more than 60 s after any mark \
            (max |diff| \(worstFar)), \(workAgree)/\(work) (\(pct(workAgree, work)) %) of all workout windows (\(missSameMask) misses not explained by a mark the live chain had not yet received); \
            \(work - far) workout windows excluded
            """)
        XCTAssertLessThanOrEqual(worstInput, 1e-6)
        XCTAssertLessThanOrEqual(worstRaw, 1e-6)
        XCTAssertEqual(missSameMask, 0)
        XCTAssertGreaterThan(far, 0)
        XCTAssertGreaterThanOrEqual(Double(farAgree), 0.99 * Double(far))
    }
}
