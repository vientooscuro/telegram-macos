import DocumentXPC
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testServerTextClearsLocalPlaceholderProvenance() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        func id(_ value: Int32) -> MessageId { MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: value) }
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
            let messages = (1...2).map { value in
                StoreMessage(id: id(Int32(value)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                             timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil,
                             authorId: peerId, text: "placeholder",
                             attributes: [DeletedMessageAttribute(date: 101, isSafeForMacHistory: true, isArchivePlaceholder: true,
                                                                  localArchiveDatabaseId: "db", localArchiveSequence: 1,
                                                                  localArchiveEventTime: 101, localArchiveSourceRank: 1)], media: [])
            }
            _ = transaction.addMessages(messages, location: .Random)
        })
        let page = DocumentRelayArchivePage(messages: [
            .init(messageId: 1, text: "server text", senderId: 42, date: 100, outgoing: false),
        ], hasMore: false, nextOffset: 1)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restore(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), true)
        let descriptor = DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 10, width: 64, height: 32)
        let resource = RemoteDeletedArchiveMedia.resource(for: 2, account: account, peerId: peerId, size: descriptor.size)
        let media = RemoteDeletedArchiveMedia.build(descriptor, resource: resource)
        let serverMedia = DocumentRelayArchiveMessage(messageId: 2, text: "server caption", senderId: 42, date: 100, outgoing: false, media: descriptor)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreMedia(serverMedia, descriptor: descriptor, media: media,
            resourceId: resource.id, into: account, recordId: account.id, accountPeerId: account.peerId, peerId: peerId,
            contentSettings: .default, isAllowed: { true })), true)
        let local = (1...2).map { value in
            MessageSavingRecord(id: "\(value)", accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(),
                                messageId: Int32(value), namespace: Namespaces.Message.Cloud, date: 100,
                                authorId: peerId.toInt64(), authorName: "Peer", text: "stale local", kind: .deleted,
                                savedAt: 102, topicId: 0)
        }
        XCTAssertEqual(archiveImportResult(LocalDeletedArchiveHistoryImport.restore(local, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, databaseId: "db", sequences: [2, 3], isAllowed: { true })), true)
        let messages = try XCTUnwrap(archiveImportResult(account.postbox.transaction { transaction in
            [transaction.getMessage(id(1)), transaction.getMessage(id(2))]
        }))
        XCTAssertEqual(messages[0]?.text, "server text")
        XCTAssertEqual(messages[1]?.text, "server caption")
        for message in messages {
            let marker = try XCTUnwrap(message?.attributes.compactMap { $0 as? DeletedMessageAttribute }.first)
            XCTAssertFalse(marker.isArchivePlaceholder)
            XCTAssertNil(marker.localArchiveDatabaseId)
            XCTAssertNil(marker.localArchiveSequence)
            XCTAssertNil(marker.localArchiveEventTime)
            XCTAssertNil(marker.localArchiveSourceRank)
        }
    }

    func testLocalArchiveProvenanceSurvivesEncodingAndPlaceholderRemoval() {
        let encoder = PostboxEncoder()
        DeletedMessageAttribute(date: 123, mediaPath: "media", isSafeForMacHistory: true, isArchivePlaceholder: true,
                                localArchiveDatabaseId: "db", localArchiveSequence: 42, localArchiveEventTime: 123, localArchiveSourceRank: 1).encode(encoder)
        let decoded = DeletedMessageAttribute(decoder: PostboxDecoder(buffer: MemoryBuffer(data: encoder.makeData())))
        XCTAssertEqual(decoded.localArchiveDatabaseId, "db")
        XCTAssertEqual(decoded.localArchiveSequence, 42)
        XCTAssertEqual(decoded.localArchiveEventTime, 123)
        XCTAssertEqual(decoded.localArchiveSourceRank, 1)
        let cleared = decoded.withoutArchivePlaceholder()
        XCTAssertFalse(cleared.isArchivePlaceholder)
        XCTAssertEqual(cleared.localArchiveDatabaseId, "db")
        XCTAssertEqual(cleared.localArchiveSequence, 42)
        XCTAssertEqual(cleared.localArchiveEventTime, 123)
        XCTAssertEqual(cleared.localArchiveSourceRank, 1)
    }

    func testLocalRestorePreservesPlaceholderCaptionAndForwardMetadata() throws {
        let directory = try archiveFixtureDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("photo.bin")
        try Data([1, 2, 3]).write(to: path)
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        func id(_ value: Int32) -> MessageId { MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: value) }
        let forward = StoreMessageForwardInfo(authorId: peerId, sourceId: peerId, sourceMessageId: nil,
                                              date: 88, authorSignature: "signature", psaType: nil, flags: [])
        func stored(_ value: Int32, _ text: String, placeholder: Bool) -> StoreMessage {
            StoreMessage(id: id(value), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                         timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: forward,
                         authorId: peerId, text: text,
                         attributes: [DeletedMessageAttribute(date: 101, isSafeForMacHistory: true, isArchivePlaceholder: placeholder)], media: [])
        }
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
            _ = transaction.addMessages([stored(1, "placeholder", placeholder: true), stored(2, "server caption", placeholder: false),
                                         stored(3, "server text", placeholder: false), stored(4, "placeholder", placeholder: true)], location: .Random)
        })
        func record(_ value: Int32, path: String?) -> MessageSavingRecord {
            .init(id: "\(value)", accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(), messageId: value,
                  namespace: Namespaces.Message.Cloud, date: 100, authorId: peerId.toInt64(), authorName: "Peer",
                  text: "", kind: .deleted, savedAt: 101, topicId: 0, mediaPath: path,
                  mediaKind: path == nil ? nil : .photo, mediaWidth: 640, mediaHeight: 480)
        }
        let records = [record(1, path: nil), record(2, path: path.path), record(3, path: nil), record(4, path: path.path)]
        XCTAssertEqual(archiveImportResult(LocalDeletedArchiveHistoryImport.restore(records, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, isAllowed: { true })), true)
        let messages = try XCTUnwrap(archiveImportResult(account.postbox.transaction { transaction in
            (1...4).map { transaction.getMessage(id(Int32($0))) }
        }))
        XCTAssertEqual(messages[0]?.text, "placeholder")
        XCTAssertTrue(messages[0]?.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true } == true)
        XCTAssertEqual(messages[1]?.text, "server caption")
        XCTAssertTrue(messages[1]?.media.first is TelegramMediaImage)
        XCTAssertEqual(messages[1]?.forwardInfo?.date, 88)
        XCTAssertEqual(messages[1]?.forwardInfo?.authorSignature, "signature")
        XCTAssertEqual(messages[2]?.text, "server text")
        XCTAssertEqual(messages[3]?.text, "")
        XCTAssertTrue(messages[3]?.media.first is TelegramMediaImage)
        XCTAssertFalse(messages[3]?.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true } ?? true)
    }
    func testLocalProvenanceProtectsServerAndForeignDatabaseVersions() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        func id(_ value: Int32) -> MessageId { MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: value) }
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
            let server = StoreMessage(id: id(1), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil,
                authorId: peerId, text: "server", attributes: [DeletedMessageAttribute(date: 101, isSafeForMacHistory: true)], media: [])
            _ = transaction.addMessages([server], location: .Random)
        })
        func record(_ message: Int32, _ text: String) -> MessageSavingRecord {
            .init(id: text, accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(), messageId: message,
                  namespace: Namespaces.Message.Cloud, date: 100, authorId: peerId.toInt64(), authorName: "Peer",
                  text: text, kind: .deleted, savedAt: 101, topicId: 0)
        }
        func restore(_ message: Int32, _ text: String, database: String, sequence: Int64) -> Bool? {
            archiveImportResult(LocalDeletedArchiveHistoryImport.restore([record(message, text)], into: account, recordId: account.id,
                accountPeerId: account.peerId, peerId: peerId, databaseId: database, sequences: [sequence], isAllowed: { true }))
        }
        XCTAssertEqual(restore(1, "old local", database: "db1", sequence: 1), true)
        XCTAssertEqual(restore(2, "A", database: "db1", sequence: 1), true)
        XCTAssertEqual(restore(2, "B", database: "db1", sequence: 2), true)
        XCTAssertEqual(restore(2, "A", database: "db1", sequence: 3), true)
        XCTAssertEqual(restore(2, "stale", database: "db1", sequence: 1), true)
        XCTAssertEqual(restore(2, "foreign", database: "db2", sequence: 100), true)
        let messages = try XCTUnwrap(archiveImportResult(account.postbox.transaction { transaction in
            (transaction.getMessage(id(1)), transaction.getMessage(id(2)))
        }))
        XCTAssertEqual(messages.0?.text, "server")
        XCTAssertEqual(messages.1?.text, "A")
        let marker = try XCTUnwrap(messages.1?.attributes.compactMap { $0 as? DeletedMessageAttribute }.first)
        XCTAssertEqual(marker.localArchiveDatabaseId, "db1")
        XCTAssertEqual(marker.localArchiveSequence, 3)
    }

}
