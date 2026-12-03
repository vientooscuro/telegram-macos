import XCTest
@testable import SettingsUI

final class ForkUpdatesPolicyTests: XCTestCase {
    func testFailedAttemptBacksOffAcrossActivations() {
        XCTAssertTrue(ForkUpdatesPolicy.shouldStart(now: 10000, lastCheck: 0, lastAttempt: 0, enabled: true, inFlight: false))
        XCTAssertFalse(ForkUpdatesPolicy.shouldStart(now: 10001, lastCheck: 0, lastAttempt: 10000, enabled: true, inFlight: false))
        XCTAssertTrue(ForkUpdatesPolicy.shouldStart(now: 10900, lastCheck: 0, lastAttempt: 10000, enabled: true, inFlight: false))
        XCTAssertFalse(ForkUpdatesPolicy.shouldStart(now: 10900, lastCheck: 10000, lastAttempt: 10000, enabled: true, inFlight: false))
        XCTAssertTrue(ForkUpdatesPolicy.shouldStart(now: 100, lastCheck: 10000, lastAttempt: 10000, enabled: true, inFlight: false))
    }

    func testChangedSettingsDiscardInFlightResponse() {
        XCTAssertTrue(ForkUpdatesPolicy.acceptsResponse(requestRevision: 1, currentRevision: 1, requestedPrereleases: true, currentPrereleases: true, enabled: true))
        XCTAssertFalse(ForkUpdatesPolicy.acceptsResponse(requestRevision: 1, currentRevision: 2, requestedPrereleases: true, currentPrereleases: true, enabled: true))
        XCTAssertFalse(ForkUpdatesPolicy.acceptsResponse(requestRevision: 1, currentRevision: 1, requestedPrereleases: true, currentPrereleases: false, enabled: true))
        XCTAssertFalse(ForkUpdatesPolicy.acceptsResponse(requestRevision: 1, currentRevision: 1, requestedPrereleases: true, currentPrereleases: true, enabled: false))
    }
}
