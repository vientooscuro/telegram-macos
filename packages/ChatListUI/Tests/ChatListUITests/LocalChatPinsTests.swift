import Postbox
import TelegramCore
import XCTest
@testable import ChatListUI

final class LocalChatPinsTests: XCTestCase {
    func testLocalPinFollowsServerPinsAndReplacesOlderCopy() {
        let old = item(1, pin: nil, timestamp: 10)
        let updated = item(1, pin: 0, timestamp: 11)
        let server = item(2, pin: 3, timestamp: 20)
        let duplicate = item(2, pin: 1, timestamp: 20)
        let list = EngineChatList(items: [old, server], groupItems: [], additionalItems: [], hasEarlier: true, hasLater: false, isLoading: false)

        let result = LocalChatPins.merge([updated, duplicate], into: list)

        XCTAssertEqual(result.items.map(\.id), [old.id, server.id])
        XCTAssertEqual(result.items[0].index, .chatList(ChatListIndex(pinningIndex: 4, messageIndex: MessageIndex(id: MessageId(peerId: PeerId(1), namespace: 0, id: 1), timestamp: 11))))
        XCTAssertEqual(result.items[1].index, server.index)
    }

    func testLocalPinsStayOutOfOlderPages() {
        let server = item(2, pin: nil, timestamp: 20)
        let list = EngineChatList(items: [server], groupItems: [], additionalItems: [], hasEarlier: true, hasLater: true, isLoading: false)
        XCTAssertTrue(LocalChatPins.merge([item(1, pin: 0, timestamp: 10)], into: list) === list)
    }

    private func item(_ value: Int64, pin: UInt16?, timestamp: Int32) -> EngineChatList.Item {
        let peerId = PeerId(value)
        let id = MessageId(peerId: peerId, namespace: 0, id: 1)
        return EngineChatList.Item(
            id: .chatList(peerId), index: .chatList(ChatListIndex(pinningIndex: pin, messageIndex: MessageIndex(id: id, timestamp: timestamp))),
            messages: [], readCounters: nil, isMuted: false, draft: nil, threadData: nil,
            renderedPeer: EngineRenderedPeer(peerId: peerId, peers: [:], associatedMedia: [:]),
            presence: nil, hasUnseenMentions: false, hasUnseenReactions: false, hasUnseenPollVotes: false,
            forumTopicData: nil, topForumTopicItems: [], hasFailed: false, isContact: false, autoremoveTimeout: nil,
            storyStats: nil, displayAsTopicList: false, isPremiumRequiredToMessage: false, mediaDraftContentType: nil
        )
    }
}
