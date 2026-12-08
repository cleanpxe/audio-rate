import XCTest
@testable import AudioRateCore

final class StrapReadinessTests: XCTestCase {
    func testNothingReadyYet() {
        XCTAssertEqual(StrapReadiness.waitingText(ready: []), "waiting for features: hr –, streaming –, time –")
    }

    func testPartialProgressIsShown() {
        XCTAssertEqual(StrapReadiness.waitingText(ready: ["feature_hr", "feature_polar_online_streaming"]),
                       "waiting for features: hr ✓, streaming ✓, time –")
    }

    func testAllNeededReadyIsNotAFailure() {
        XCTAssertNil(StrapReadiness.failureText(ready: ["feature_hr", "feature_polar_online_streaming", "feature_polar_device_time_setup", "feature_battery_info"],
                                                unavailable: ["feature_device_info"]))
    }

    func testTimedOutFeatureSetNamesTheMissingOnesAndTheLikelyCause() {
        // Ray's phone, 10-11: HR arrived, the Polar services never did — another phone held the strap.
        let text = StrapReadiness.failureText(ready: ["feature_hr", "feature_polar_online_streaming"], unavailable: [])
        XCTAssertEqual(text, "features not ready: time (hr ✓, streaming ✓) — another phone or app is probably holding the strap; close the other capture app, Polar Flow / Beat and any trainer app, then Seek again")
    }

    func testUnavailableIsSaidSeparately() {
        let text = StrapReadiness.failureText(ready: ["feature_hr"], unavailable: ["feature_polar_device_time_setup"])
        XCTAssertEqual(text, "features not ready: streaming; unavailable on this device: time (hr ✓) — another phone or app is probably holding the strap; close the other capture app, Polar Flow / Beat and any trainer app, then Seek again")
    }
}
