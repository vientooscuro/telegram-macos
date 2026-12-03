import InAppSettings
import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

final class ChatTitleAndBannedChatSettingsTests: XCTestCase {
    func testKnownPhoneIsOnlyTheDefaultTitleForAnUnlistedRegularUser() {
        func title(phone: String? = "12025550123", hasName: Bool = true, isContact: Bool = false, support: Bool = false, bot: Bool = false, hide: Bool = false) -> String? {
            ChatHeaderPhoneTitle.override(phone: phone, hasName: hasName, isContact: isContact, isSupport: support, isBot: bot, hidesPhone: hide)
        }

        XCTAssertEqual(title(), "12025550123")
        XCTAssertNil(title(hide: true))
        XCTAssertNil(title(isContact: true))
        XCTAssertNil(title(support: true))
        XCTAssertNil(title(bot: true))
        XCTAssertNil(title(phone: nil))
        XCTAssertEqual(title(hasName: false, hide: true), "")
    }

    func testBansCanCloseTheSameOpenChatButVoluntaryLeavesCannot() {
        let member = channel(.member)
        let banned = channel(.kicked)
        XCTAssertTrue(BannedChatRetention.shouldClose(previous: member, current: banned, keepsBannedChats: false))
        XCTAssertFalse(BannedChatRetention.shouldClose(previous: member, current: banned, keepsBannedChats: true))
        XCTAssertFalse(BannedChatRetention.shouldClose(previous: member, current: channel(.left), keepsBannedChats: false))
        XCTAssertFalse(BannedChatRetention.shouldClose(previous: banned, current: banned, keepsBannedChats: false))
        XCTAssertFalse(BannedChatRetention.shouldClose(previous: member, current: channel(.kicked, id: 2), keepsBannedChats: false))
        XCTAssertFalse(BannedChatRetention.shouldClose(previous: nil, current: banned, keepsBannedChats: false))

        let groupId = PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(1))
        func group(_ membership: TelegramGroupMembership) -> TelegramGroup {
            TelegramGroup(id: groupId, title: "Group", photo: [], participantCount: 3, role: .member,
                          membership: membership, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 1, version: 0)
        }
        XCTAssertTrue(BannedChatRetention.shouldClose(previous: group(.Member), current: group(.Removed), keepsBannedChats: false))
        XCTAssertFalse(BannedChatRetention.isBanned(group(.Left)))
    }

    private func channel(_ status: TelegramChannelParticipationStatus, id: Int64 = 1) -> TelegramChannel {
        TelegramChannel(id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(id)), accessHash: nil,
                        title: "Channel", username: nil, photo: [], creationDate: 1, version: 0, participationStatus: status,
                        info: .broadcast(.init(flags: [])), flags: [], restrictionInfo: nil, adminRights: nil, bannedRights: nil,
                        defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil,
                        profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil,
                        subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
    }
}
