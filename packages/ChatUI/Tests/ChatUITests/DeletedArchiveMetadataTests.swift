import DocumentXPC
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testArchiveMetadataRestoresEntitiesContextAndPreservesLiveMessage() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let sourceId = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(145))
        let liveId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 20)
        let source = TelegramChannel(id: sourceId, accessHash: nil, title: "Source", username: nil, photo: [],
            creationDate: 0, version: 0, participationStatus: .member, info: .broadcast(.init(flags: [])), flags: [], restrictionInfo: nil,
            adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil,
            backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil,
            subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([user(peerId, name: "Peer"), source], update: { _, updated in updated })
            transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in
                CachedUserData().withUpdatedAutoremoveTimeout(.known(nil))
            })
            _ = transaction.addMessages([StoreMessage(id: liveId, customStableId: nil, globallyUniqueId: nil,
                groupingKey: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [],
                localTags: [], forwardInfo: nil, authorId: peerId, text: "Live", attributes: [], media: [])], location: .Random)
        })
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let metadata = try decoder.decode(DocumentRelayArchiveMetadata.self, from: Data("""
        {"v":1,"thread_id":7,"reply_to_message_id":8,"grouped_id":88,"entities":[{"type":"bold","offset":1,"length":2}],"forward":{"date":100,"source_peer":{"kind":"channel","id":145},"source_message_id":17,"signature":"Author"}}
        """.utf8))
        XCTAssertTrue(metadata.isValid(for: "A😀B"))
        let hidden = try decoder.decode(DocumentRelayArchiveMetadata.self, from: Data("""
        {"v":1,"forward":{"date":100,"signature":"Hidden author"}}
        """.utf8))
        let page = DocumentRelayArchivePage(messages: [
            .init(messageId: 20, text: "A😀B", senderId: 42, date: 101, outgoing: false, metadata: metadata),
            .init(messageId: 21, text: "A😀B", senderId: 42, date: 101, outgoing: false, metadata: metadata),
            .init(messageId: 22, text: "hidden", senderId: 42, date: 101, outgoing: false, metadata: hidden),
        ], hasMore: false, nextOffset: 3)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restore(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), true)
        let messages = archiveImportResult(account.postbox.transaction { transaction in
            (transaction.getMessage(liveId), transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 21)))
        })
        XCTAssertEqual(messages?.0?.text, "Live")
        XCTAssertNil(messages?.0?.threadId)
        XCTAssertEqual(messages?.1?.text, "A😀B")
        XCTAssertEqual(messages?.1?.threadId, 7)
        XCTAssertEqual(messages?.1?.groupingKey, 88)
        XCTAssertEqual(messages?.1?.forwardInfo?.source?.id, sourceId)
        XCTAssertEqual(messages?.1?.forwardInfo?.author?.id, sourceId)
        XCTAssertEqual(messages?.1?.forwardInfo?.sourceMessageId?.peerId, sourceId)
        XCTAssertEqual(messages?.1?.forwardInfo?.sourceMessageId?.id, 17)
        XCTAssertEqual(messages?.1?.attributes.compactMap { $0 as? ReplyMessageAttribute }.first?.messageId.id, 8)
        let entity = messages?.1?.attributes.compactMap { $0 as? TextEntitiesMessageAttribute }.first?.entities.first
        XCTAssertEqual(entity?.range, 1 ..< 3)
        XCTAssertEqual(entity?.type, .Bold)
        let hiddenMessage = archiveImportResult(account.postbox.transaction { $0.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 22)) })
        XCTAssertEqual(hiddenMessage??.forwardInfo?.authorSignature, "Hidden author")
        XCTAssertNil(hiddenMessage??.forwardInfo?.author)
    }
}
