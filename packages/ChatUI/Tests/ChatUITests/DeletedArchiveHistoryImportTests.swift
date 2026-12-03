import DocumentXPC
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testLocalArchiveRestoresPhotoWithoutOverwritingLiveMessages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("photo.bin")
        try Data([1, 2, 3]).write(to: path)
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        let liveId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 11)
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
            _ = transaction.addMessages([StoreMessage(id: liveId, customStableId: nil, globallyUniqueId: nil,
                groupingKey: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [],
                localTags: [], forwardInfo: nil, authorId: peerId, text: "Live", attributes: [], media: [])], location: .Random)
        })
        func record(_ id: Int32, accountId: Int64) -> MessageSavingRecord {
            .init(id: "record-\(id)", accountPeerId: accountId, peerId: peerId.toInt64(), messageId: id,
                  namespace: Namespaces.Message.Cloud, date: 101, authorId: peerId.toInt64(), authorName: "Peer",
                  text: "[Photo]", kind: .deleted, savedAt: 102, topicId: 0, mediaPath: path.path,
                  mediaKind: .photo, mediaWidth: 640, mediaHeight: 480)
        }
        let records = [record(11, accountId: account.peerId.toInt64()), record(12, accountId: account.peerId.toInt64()),
                       record(13, accountId: account.peerId.toInt64() + 1)]
        func restore(_ allowed: Bool) -> Bool? {
            archiveImportResult(LocalDeletedArchiveHistoryImport.restore(records, into: account, recordId: account.id,
                accountPeerId: account.peerId, peerId: peerId, isAllowed: { allowed }))
        }
        XCTAssertEqual(restore(false), false)
        XCTAssertEqual(restore(true), true)
        let messages = archiveImportResult(account.postbox.transaction { transaction in
            (transaction.getMessage(liveId), transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 12)),
             transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 13)))
        })
        XCTAssertEqual(messages?.0?.text, "Live")
        XCTAssertTrue(messages?.1?.media.first is TelegramMediaImage)
        XCTAssertEqual(messages?.1?.text, "")
        XCTAssertNil(messages?.2)
    }

    func testArchiveImportIsAccountScopedAndNeverOverwritesLiveHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        let account = try openAccount(at: directory.appendingPathComponent("authorized").path).account
        let other = try openAccount(at: directory.appendingPathComponent("other").path).account
        XCTAssertEqual(other.peerId, account.peerId)
        XCTAssertNotEqual(other.id, account.id)
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        let liveId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 11)
        let missingId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 12)
        let page = DocumentRelayArchivePage(messages: [
            .init(messageId: liveId.id, text: "Stale copy", senderId: 42, date: 100, outgoing: false),
            .init(messageId: missingId.id, text: "Archived text", senderId: nil, date: 101, outgoing: true),
        ], hasMore: false, nextOffset: 2)

        for destination in [account, other] {
            _ = archiveImportResult(destination.postbox.transaction { transaction in
                transaction.updatePeersInternal([person], update: { _, updated in updated })
                transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in
                    CachedUserData().withUpdatedAutoremoveTimeout(.known(nil))
                })
                if destination.id == account.id {
                    let live = StoreMessage(id: liveId, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                                            timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil,
                                            authorId: peerId, text: "Current message", attributes: [], media: [])
                    _ = transaction.addMessages([live], location: .Random)
                }
            })
        }

        func restore(into destination: Account, allowed: Bool) -> Bool? {
            return archiveImportResult(DeletedArchiveHistoryImport.restore(page, into: destination, recordId: account.id,
                accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { allowed }))
        }

        XCTAssertEqual(restore(into: other, allowed: true), false)
        XCTAssertEqual(restore(into: account, allowed: false), false)
        let storedWhileCancelled = archiveImportResult(account.postbox.transaction { transaction in
            return transaction.getMessage(missingId) != nil
        })
        XCTAssertEqual(storedWhileCancelled, false)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreFoundCount(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), 1)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreFoundCount(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), 0)
        let mediaOnly = DocumentRelayArchivePage(messages: [
            .init(messageId: 14, text: "", senderId: 42, date: 101, outgoing: false,
                  media: .init(kind: .photo, mimeType: "image/jpeg", size: 10, width: 64, height: 32)),
        ], hasMore: false, nextOffset: 1)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreFoundCount(mediaOnly, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), 1)
        XCTAssertEqual(restore(into: account, allowed: true), true)
        XCTAssertEqual(restore(into: account, allowed: true), true)

        let stored = archiveImportResult(account.postbox.transaction { transaction in
            return (transaction.getMessage(liveId), transaction.getMessage(missingId))
        })
        XCTAssertEqual(stored?.0?.text, "Current message")
        XCTAssertEqual(stored?.0?.isLocallyDeleted, false)
        let restored = try XCTUnwrap(stored?.1)
        XCTAssertEqual(restored.text, "Archived text")
        XCTAssertEqual(restored.timestamp, 101)
        XCTAssertTrue(restored.attributes.contains { ($0 as? DeletedMessageAttribute)?.isSafeForMacHistory == true })
        let otherStored = archiveImportResult(other.postbox.transaction { transaction in
            return transaction.getMessage(liveId) != nil || transaction.getMessage(missingId) != nil
        })
        XCTAssertEqual(otherStored, false)

        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in
                CachedUserData().withUpdatedAutoremoveTimeout(.known(nil)).withUpdatedFlags([.copyProtectionEnabled])
            })
        })
        XCTAssertEqual(restore(into: account, allowed: true), true)
    }

    func testRelayAttachmentsRestoreOnlyMissingOrArchivedMessages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let peer = user(peerId, name: "Peer")
        let liveId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 20)
        let archivedId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 21)
        let attachmentOnlyId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 22)
        let descriptor = DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 10, width: 64, height: 32)
        let _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer], update: { _, updated in updated })
            _ = transaction.addMessages([StoreMessage(id: liveId, customStableId: nil, globallyUniqueId: nil, groupingKey: nil,
                threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [],
                forwardInfo: nil, authorId: peerId, text: "Live", attributes: [], media: [])], location: .Random)
        })
        let original = DocumentRelayArchiveMessage(messageId: archivedId.id, text: "Archived caption", senderId: 42, date: 101, outgoing: false)
        let page = DocumentRelayArchivePage(messages: [original], hasMore: false, nextOffset: 1)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restore(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), true)

        func attach(_ id: MessageId, text: String, allowed: Bool) -> Bool? {
            let message = DocumentRelayArchiveMessage(messageId: id.id, text: text, senderId: 42, date: 102, outgoing: false, media: descriptor)
            let resource = RemoteDeletedArchiveMedia.resource(for: id.id, account: account, peerId: peerId, size: descriptor.size)
            let media = RemoteDeletedArchiveMedia.build(descriptor, resource: resource)
            return archiveImportResult(DeletedArchiveHistoryImport.restoreMedia(message, descriptor: descriptor, media: media,
                resourceId: resource.id, into: account, recordId: account.id, accountPeerId: account.peerId,
                peerId: peerId, contentSettings: .default, isAllowed: { allowed }))
        }
        XCTAssertEqual(attach(liveId, text: "Stale", allowed: true), false)
        XCTAssertEqual(attach(attachmentOnlyId, text: "", allowed: false), false)
        XCTAssertEqual(attach(archivedId, text: "Other server text", allowed: true), true)
        XCTAssertEqual(attach(attachmentOnlyId, text: "", allowed: true), true)
        let messages = archiveImportResult(account.postbox.transaction { transaction in
            [liveId, archivedId, attachmentOnlyId].map { transaction.getMessage($0) }
        })
        XCTAssertEqual(messages?[0]?.text, "Live")
        XCTAssertTrue(messages?[0]?.media.isEmpty == true)
        XCTAssertEqual(messages?[1]?.text, "Archived caption")
        XCTAssertEqual(messages?[1]?.timestamp, 101)
        XCTAssertTrue(messages?[1]?.media.first is TelegramMediaImage)
        XCTAssertTrue(messages?[2]?.isLocallyDeleted == true)
        XCTAssertTrue(messages?[2]?.media.first is TelegramMediaImage)
    }

    private func archiveImportResult<T>(_ signal: Signal<T, NoError>, file: StaticString = #filePath, line: UInt = #line) -> T? {
        let completed = expectation(description: "Offline archive transaction")
        var result: T?
        let disposable = (signal |> deliverOnMainQueue).start(next: { value in
            result = value
            completed.fulfill()
        })
        if XCTWaiter.wait(for: [completed], timeout: 5) != .completed {
            XCTFail("Archive transaction did not finish", file: file, line: line)
        }
        disposable.dispose()
        return result
    }
}
