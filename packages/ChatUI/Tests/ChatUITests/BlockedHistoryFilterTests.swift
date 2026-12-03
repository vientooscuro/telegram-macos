import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testBlockedAuthorFilterPreservesOwnAndOtherMessages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(702))
        let peer = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(703))
        let accountUser = user(account.peerId, name: "Self")
        let otherUser = user(other, name: "Blocked")
        let chatUser = user(peer, name: "Chat")
        func store(_ id: Int32, _ author: PeerId) -> StoreMessage {
            StoreMessage(id: MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: id), customStableId: nil,
                         globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: id, flags: [.Incoming], tags: [],
                         globalTags: [], localTags: [], forwardInfo: nil, authorId: author, text: "Message", attributes: [], media: [])
        }
        let messages = blockedFilterResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([accountUser, otherUser, chatUser], update: { _, updated in updated })
            _ = transaction.addMessages([store(1, account.peerId), store(2, other), store(3, peer)], location: .Random)
            return (1...3).map { transaction.getMessage(MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: Int32($0))) }
        })
        let filter = ChatHistoryMessageFilter(hidesServiceMessages: false, filtersIncomingMessages: false, ignoresCase: false,
                                              patterns: [], blockedPeerIds: [account.peerId, other], accountPeerId: account.peerId)
        XCTAssertTrue(filter.isActive)
        XCTAssertNil(filter.reason(for: try XCTUnwrap(messages?[0])))
        XCTAssertEqual(filter.reason(for: try XCTUnwrap(messages?[1])), .blocked)
        XCTAssertNil(filter.reason(for: try XCTUnwrap(messages?[2])))
    }
    private func blockedFilterResult<T>(_ signal: Signal<T, NoError>) -> T? {
        let completed = expectation(description: "Blocked filter transaction")
        var result: T?
        let disposable = (signal |> deliverOnMainQueue).start(next: { value in
            result = value
            completed.fulfill()
        })
        if XCTWaiter.wait(for: [completed], timeout: 5) != .completed { XCTFail("Transaction did not finish") }
        disposable.dispose()
        return result
    }
}
