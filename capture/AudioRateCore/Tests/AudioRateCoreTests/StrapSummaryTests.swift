import XCTest
@testable import AudioRateCore

final class StrapSummaryTests: XCTestCase {
    func testPolarEpochMatchesTheSdkDocument() {
        let unix = PolarTime.unixNs(fromPolarNs: 599_616_000_000_000_000)
        XCTAssertEqual(unix, 1_546_300_800_000_000_000)
        XCTAssertEqual(PolarTime.polarNs(fromUnixNs: unix), 599_616_000_000_000_000)
    }

    func testChooseAccPrefers100Hz4G16Bit() {
        let offered: [String: [UInt32]] = ["sample_rate": [25, 50, 100, 200], "range": [2, 4, 8], "resolution": [16], "channels": [3]]
        XCTAssertEqual(StreamSettingsRecord.chooseAcc(offered: offered),
                       ["sample_rate": 100, "range": 4, "resolution": 16, "channels": 3])
    }

    func testChooseAccFallsBackToMaxWhenPreferredAbsent() {
        let offered: [String: [UInt32]] = ["sample_rate": [200], "range": [8], "resolution": [16]]
        XCTAssertEqual(StreamSettingsRecord.chooseAcc(offered: offered), ["sample_rate": 200, "range": 8, "resolution": 16])
    }

    func testChooseMax() {
        let offered: [String: [UInt32]] = ["sample_rate": [130], "resolution": [14], "channels": [1]]
        XCTAssertEqual(StreamSettingsRecord.chooseMax(offered: offered), ["sample_rate": 130, "resolution": 14, "channels": 1])
    }

    func testStreamAccumulatorCountsGapsAndFirstOffset() {
        var a = StrapStreamAccumulator()
        a.add(packetArrivalNs: 1_000_000_000_000, sampleTsNs: [10_000_000_000, 10_007_692_307, 10_015_384_615])
        a.add(packetArrivalNs: 1_002_100_000_000, sampleTsNs: [12_015_384_615, 12_023_076_923])
        let s = a.stats()
        XCTAssertEqual(s.packets, 2)
        XCTAssertEqual(s.samples, 5)
        XCTAssertEqual(s.firstPolarTsNs, 10_000_000_000)
        XCTAssertEqual(s.lastPolarTsNs, 12_023_076_923)
        XCTAssertEqual(s.maxGapMs, 2000, accuracy: 1e-6)
        XCTAssertEqual(s.firstArrivalMinusPolarMs!, (1_000_000_000_000.0 - 10_000_000_000.0) / 1e6, accuracy: 1e-6)
        XCTAssertFalse(s.endedEarly)
    }

    func testRRAccumulator() {
        var r = StrapRRAccumulator()
        r.add(rrsMs: [777, 780], contact: true)
        r.add(rrsMs: [], contact: false)
        r.add(rrsMs: [790], contact: true)
        let s = r.stats()
        XCTAssertEqual(s.packets, 3); XCTAssertEqual(s.packetsWithRr, 2); XCTAssertEqual(s.rrCount, 3); XCTAssertEqual(s.contactTruePackets, 2)
    }

    func testMetadataSchemaTwoWithStrapNullAndValue() throws {
        var m = SessionMetadata(appVersion: "0.1", createdAt: Date(timeIntervalSince1970: 0),
                                bundleIdLocal: "TEST_2026-09-23_141502",
                                readbacks: CaptureReadbacksTests.allGood, faults: [])
        var json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertTrue(json.contains("\"schema_version\" : 3"))
        XCTAssertTrue(json.contains("\"strap\" : null"))
        let st = StrapStreamStats(packets: 1, samples: 2, firstPolarTsNs: 1, lastPolarTsNs: 2, maxGapMs: 1, firstArrivalMinusPolarMs: 0, endedEarly: false, lastError: nil)
        m.strap = StrapSummary(deviceId: "00000000", name: "Polar H10 00000000", batteryPercent: 100,
                               deviceInfo: ["firmware_revision": "5.0.0"], localTimeSetUnixNs: 5, localTimeReadbackUnixNs: 6,
                               ecg: StreamSettingsRecord(offered: ["sample_rate": [130]], chosen: ["sample_rate": 130]),
                               acc: nil, rr: StrapRRStats(packets: 0, packetsWithRr: 0, rrCount: 0, contactTruePackets: 0),
                               ecgStats: st, accStats: st, disconnects: 0, files: ["h10_rr.csv"])
        json = String(decoding: try SessionMetadata.encoder().encode(m), as: UTF8.self)
        XCTAssertTrue(json.contains("\"device_id\" : \"00000000\""))
        XCTAssertEqual(try SessionMetadata.decoder().decode(SessionMetadata.self, from: Data(json.utf8)), m)
    }

    func testStrapConnectedIsInformational() {
        var r = CaptureReadbacksTests.allGood
        r.strapConnected = false
        XCTAssertEqual(r.validate(), [])
        XCTAssertEqual(BundlePaths.rrFileName, "h10_rr.csv")
        XCTAssertEqual(BundlePaths.ecgFileName, "h10_ecg.csv")
        XCTAssertEqual(BundlePaths.accFileName, "h10_acc.csv")
    }
}
