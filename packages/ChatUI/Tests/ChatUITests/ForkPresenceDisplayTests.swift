import InAppSettings
import XCTest

final class ForkPresenceDisplayTests: XCTestCase {
    func testExactFormatWinsAndRelativeOverridesOnlyTheExpandedDefault() {
        for defaultValue in [false, true] {
            XCTAssertEqual(ForkPresenceDisplay(exactLastSeen: false, relativeLastSeen: false).expanded(defaultValue), defaultValue)
            XCTAssertFalse(ForkPresenceDisplay(exactLastSeen: false, relativeLastSeen: true).expanded(defaultValue))
            XCTAssertTrue(ForkPresenceDisplay(exactLastSeen: true, relativeLastSeen: false).expanded(defaultValue))
            XCTAssertTrue(ForkPresenceDisplay(exactLastSeen: true, relativeLastSeen: true).expanded(defaultValue))
        }
    }

    func testOfflineDotRespectsCurrentPresenceAndOtherBadges() {
        XCTAssertTrue(ForkPresenceDisplay.showsOfflineDot(enabled: true, online: false, hasTimer: false, isSubscription: false))
        XCTAssertFalse(ForkPresenceDisplay.showsOfflineDot(enabled: false, online: false, hasTimer: false, isSubscription: false))
        XCTAssertFalse(ForkPresenceDisplay.showsOfflineDot(enabled: true, online: true, hasTimer: false, isSubscription: false))
        XCTAssertFalse(ForkPresenceDisplay.showsOfflineDot(enabled: true, online: false, hasTimer: true, isSubscription: false))
        XCTAssertFalse(ForkPresenceDisplay.showsOfflineDot(enabled: true, online: false, hasTimer: false, isSubscription: true))
    }
}
