import InAppSettings
import TelegramCore
import XCTest

final class PinnedMessageNotificationVisibilityTests: XCTestCase {
    func testSuppressesOnlyIncomingPinEventsWhenEnabled() {
        let pin = TelegramMediaAction(action: .pinnedMessageUpdated)
        XCTAssertTrue(PinnedMessageNotificationVisibility.suppresses(media: [pin], isReaction: false, hidesPinned: true))
        XCTAssertFalse(PinnedMessageNotificationVisibility.suppresses(media: [pin], isReaction: false, hidesPinned: false))
        XCTAssertFalse(PinnedMessageNotificationVisibility.suppresses(media: [pin], isReaction: true, hidesPinned: true))
        XCTAssertFalse(PinnedMessageNotificationVisibility.suppresses(media: [], isReaction: false, hidesPinned: true))
    }
}
