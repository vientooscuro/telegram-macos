import InAppSettings
import XCTest

final class MentionPingPolicyTests: XCTestCase {
    func testMutedGroupMentionsRespectPreferenceWithoutChangingPrivateOrReactionNotifications() {
        XCTAssertFalse(MentionPingPolicy.bypassesMute(hasMention: true, isGroupOrChannel: true, isReaction: false, removePings: true))
        XCTAssertTrue(MentionPingPolicy.bypassesMute(hasMention: true, isGroupOrChannel: true, isReaction: false, removePings: false))
        XCTAssertTrue(MentionPingPolicy.bypassesMute(hasMention: true, isGroupOrChannel: false, isReaction: false, removePings: true))
        XCTAssertTrue(MentionPingPolicy.bypassesMute(hasMention: true, isGroupOrChannel: true, isReaction: true, removePings: true))
        XCTAssertFalse(MentionPingPolicy.bypassesMute(hasMention: false, isGroupOrChannel: true, isReaction: false, removePings: true))
    }
}
