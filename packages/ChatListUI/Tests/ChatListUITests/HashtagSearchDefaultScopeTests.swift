import Postbox
import TelegramCore
import XCTest
@testable import ChatListUI

final class HashtagSearchDefaultScopeTests: XCTestCase {
    func testOnlyImplicitSearchFromPublicBroadcastSwitchesToThisChat() {
        let publicChannel = channel(address: "public_channel", info: .broadcast(.init(flags: [])))
        let privateChannel = channel(address: nil, info: .broadcast(.init(flags: [])))
        let publicGroup = channel(address: "public_group", info: .group(.init(flags: [])))

        XCTAssertTrue(HashtagSearchDefaultScope.opensPublicPosts(for: publicChannel, isExplicit: false, prefersCurrentChat: false))
        XCTAssertFalse(HashtagSearchDefaultScope.opensPublicPosts(for: publicChannel, isExplicit: false, prefersCurrentChat: true))
        XCTAssertFalse(HashtagSearchDefaultScope.opensPublicPosts(for: publicChannel, isExplicit: true, prefersCurrentChat: false))
        XCTAssertFalse(HashtagSearchDefaultScope.opensPublicPosts(for: privateChannel, isExplicit: false, prefersCurrentChat: false))
        XCTAssertFalse(HashtagSearchDefaultScope.opensPublicPosts(for: publicGroup, isExplicit: false, prefersCurrentChat: false))
        XCTAssertTrue(HashtagSearchDefaultScope.opensPublicPosts(for: nil, isExplicit: false, prefersCurrentChat: true))
    }

    private func channel(address: String?, info: TelegramChannelInfo) -> EnginePeer {
        EnginePeer(TelegramChannel(
            id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(1)),
            accessHash: nil, title: "Channel", username: address, photo: [], creationDate: 1, version: 0, participationStatus: .member,
            info: info, flags: [], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil,
            usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil,
            profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil,
            verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil
        ))
    }
}
