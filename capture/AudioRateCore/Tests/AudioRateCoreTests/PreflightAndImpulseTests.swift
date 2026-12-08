import XCTest
@testable import AudioRateCore

final class PreflightAndImpulseTests: XCTestCase {
    private func inputs(code: String = "P07", readbacks: Bool = true, strapReady: Bool = true, signal: Bool = true,
                        battery: Int? = 80, freeBytes: Int64? = 5_000_000_000, bt: Bool = true, ref: Bool = true) -> PreflightInputs {
        PreflightInputs(participantCode: code, readbacksOk: readbacks, strapReady: strapReady, strapSignal: signal,
                        batteryPercent: battery, freeBytes: freeBytes, otherBluetoothOff: bt, referenceReady: ref)
    }
    private func state(_ items: [PreflightItem], _ id: String) -> PreflightItem.State? { items.first { $0.id == id }?.state }

    func testAllGoodPasses() {
        let items = Preflight.evaluate(inputs())
        XCTAssertTrue(items.allSatisfy { $0.state == .pass })
        XCTAssertTrue(Preflight.canRecord(items))
        XCTAssertEqual(items.map(\.id), ["readbacks", "strap", "battery", "storage", "bluetooth", "reference"])
    }
    func testStrapRequiredForParticipantsOptionalForTest() {
        XCTAssertEqual(state(Preflight.evaluate(inputs(strapReady: false)), "strap"), .fail)
        XCTAssertEqual(state(Preflight.evaluate(inputs(code: "TEST", strapReady: false)), "strap"), .warn)
        XCTAssertTrue(Preflight.canRecord(Preflight.evaluate(inputs(code: "TEST", strapReady: false))))
        XCTAssertEqual(state(Preflight.evaluate(inputs(signal: false)), "strap"), .fail)
    }
    func testBatteryStorageAndTicks() {
        XCTAssertEqual(state(Preflight.evaluate(inputs(battery: 29)), "battery"), .fail)
        XCTAssertEqual(state(Preflight.evaluate(inputs(battery: nil)), "battery"), .warn)
        XCTAssertEqual(state(Preflight.evaluate(inputs(freeBytes: 900_000_000)), "storage"), .fail)
        XCTAssertFalse(Preflight.canRecord(Preflight.evaluate(inputs(bt: false))))
        XCTAssertFalse(Preflight.canRecord(Preflight.evaluate(inputs(ref: false))))
        XCTAssertFalse(Preflight.canRecord(Preflight.evaluate(inputs(readbacks: false))))
    }
    func testPreflightInMetadata() throws {
        var m = SessionMetadata(appVersion: "0.1", createdAt: Date(timeIntervalSince1970: 0), bundleIdLocal: "TEST_2026-09-29_120000",
                                readbacks: CaptureReadbacksTests.allGood, faults: [])
        var json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertTrue(json.contains("\"preflight\" : null"))
        m.preflight = Preflight.evaluate(inputs())
        json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertEqual(try SessionMetadata.decoder().decode(SessionMetadata.self, from: Data(json.utf8)), m)
    }

    // ---- heard / felt ----
    private let ms = UInt64(1_000_000)
    private func acc(knockAt: UInt64?, amp: Double = 0.8) -> [(UInt64, Double)] {
        (0..<400).map { i in
            let t = UInt64(i) * 10 * ms
            var g = 1.0 + (i % 2 == 0 ? 0.0005 : -0.0005)
            if let k = knockAt, t == k { g += amp }
            return (t, g)
        }
    }
    func testKnockHeardAndFelt() {
        let peaks: [(UInt64, Float)] = [(1000 * ms, 0.002), (2000 * ms, 0.4), (2100 * ms, 0.003)]
        let r = ImpulseCheck.evaluate(markNs: 2200 * ms, audioPeaks: peaks, accMags: acc(knockAt: 2000 * ms), needFelt: true)
        XCTAssertTrue(r.heard); XCTAssertEqual(r.felt, true)
        XCTAssertEqual(r.heardDbfs!, 20 * log10(0.4), accuracy: 1e-4)
    }
    func testDeskKnockIsHeardNotFelt() {
        let peaks: [(UInt64, Float)] = [(2000 * ms, 0.2)]
        let r = ImpulseCheck.evaluate(markNs: 2000 * ms, audioPeaks: peaks, accMags: acc(knockAt: nil), needFelt: true)
        XCTAssertTrue(r.heard); XCTAssertEqual(r.felt, false)
    }
    func testInaudible() {
        let peaks: [(UInt64, Float)] = [(2000 * ms, 0.0017)]     // ≈ −55 dBFS (the 09-29 desk knock)
        let r = ImpulseCheck.evaluate(markNs: 2000 * ms, audioPeaks: peaks, accMags: [], needFelt: false)
        XCTAssertFalse(r.heard); XCTAssertNil(r.felt)
    }
    func testOutsideTheWindowIsIgnored() {
        let peaks: [(UInt64, Float)] = [(100 * ms, 0.9)]
        XCTAssertFalse(ImpulseCheck.evaluate(markNs: 3000 * ms, audioPeaks: peaks, accMags: [], needFelt: false).heard)
    }
}
