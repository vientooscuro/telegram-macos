import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

final class ChannelPostReactionVisibilityTests: XCTestCase {
    private func channel(broadcast: Bool) -> TelegramChannel {
        TelegramChannel(id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(4)), accessHash: nil, title: "Channel", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: broadcast ? .broadcast(.init(flags: [])) : .group(.init(flags: [])), flags: [], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
    }

    func testVisibilityForChannelGroupsAndUser() {
        let user = TelegramUser(id: PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(1)), accessHash: nil, firstName: "User", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
        let legacyGroup = TelegramGroup(id: PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(3)), title: "Group", photo: [], participantCount: 2, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0)
        let broadcast = channel(broadcast: true)
        XCTAssertTrue(ChatCompactReactions.hideChannelPostReactions(peer: broadcast, enabled: true))
        XCTAssertFalse(ChatCompactReactions.hideChannelPostReactions(peer: broadcast, enabled: false))
        XCTAssertFalse(ChatCompactReactions.hideChannelPostReactions(peer: channel(broadcast: false), enabled: true))
        XCTAssertFalse(ChatCompactReactions.hideChannelPostReactions(peer: legacyGroup, enabled: true))
        XCTAssertFalse(ChatCompactReactions.hideChannelPostReactions(peer: user, enabled: true))
        XCTAssertFalse(ChatCompactReactions.hideChannelPostReactions(peer: nil, enabled: true))
    }
}
