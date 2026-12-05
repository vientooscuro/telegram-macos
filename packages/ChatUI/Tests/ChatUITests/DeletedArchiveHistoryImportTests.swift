import DocumentXPC
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testArchiveImportStopsWhenAccessChangesBeforeMutation() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let messageId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 57)
        let person = user(peerId, name: "Peer")
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
            transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in
                CachedUserData().withUpdatedAutoremoveTimeout(.known(nil))
            })
        })
        let page = DocumentRelayArchivePage(messages: [
            .init(messageId: messageId.id, text: "Archived", senderId: 42, date: 101, outgoing: false),
        ], hasMore: false, nextOffset: 1)
        var checks = 0
        let result = archiveImportResult(DeletedArchiveHistoryImport.restoreFoundCount(page, into: account,
            recordId: account.id, accountPeerId: account.peerId, peerId: peerId,
            contentSettings: .default, isAllowed: {
                checks += 1
                return checks == 1
            }))
        XCTAssertNil(result ?? nil)
        XCTAssertEqual(checks, 2)
        let stored = archiveImportResult(account.postbox.transaction { $0.getMessage(messageId) != nil })
        XCTAssertEqual(stored, false)
    }

    func testArchivePlaceholderAttributePreservesLegacyEncoding() {
        let legacy = PostboxEncoder()
        legacy.encodeInt32(123, forKey: "d")
        legacy.encodeString("saved-file", forKey: "m")
        legacy.encodeInt32(1, forKey: "safeMac")
        let decoded = DeletedMessageAttribute(decoder: PostboxDecoder(buffer: MemoryBuffer(data: legacy.makeData())))
        XCTAssertFalse(decoded.isArchivePlaceholder)
        XCTAssertTrue(decoded.isSafeForMacHistory)
        XCTAssertEqual(decoded.mediaPath, "saved-file")

        let encoder = PostboxEncoder()
        DeletedMessageAttribute(date: 123, mediaPath: "saved-file", isSafeForMacHistory: true, isArchivePlaceholder: true).encode(encoder)
        let restored = DeletedMessageAttribute(decoder: PostboxDecoder(buffer: MemoryBuffer(data: encoder.makeData())))
        XCTAssertTrue(restored.isArchivePlaceholder)
        let cleared = restored.withoutArchivePlaceholder()
        XCTAssertFalse(cleared.isArchivePlaceholder)
        XCTAssertEqual(cleared.date, 123)
        XCTAssertEqual(cleared.mediaPath, "saved-file")
        XCTAssertTrue(cleared.isSafeForMacHistory)
    }

    func testLocalArchiveUsesLatestVersionAndKeepsLiveMessages() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        let liveId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 11)
        let archivedId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 12)
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
            _ = transaction.addMessages([StoreMessage(id: liveId, customStableId: nil, globallyUniqueId: nil,
                groupingKey: nil, threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [],
                localTags: [], forwardInfo: nil, authorId: peerId, text: "Live", attributes: [], media: [])], location: .Random)
        })
        func record(_ id: Int32, _ text: String) -> MessageSavingRecord {
            .init(id: text, accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(), messageId: id,
                  namespace: Namespaces.Message.Cloud, date: 101, authorId: peerId.toInt64(), authorName: "Peer",
                  text: text, kind: .deleted, savedAt: 102, topicId: 0)
        }
        func restore(_ records: [MessageSavingRecord], sequences: [Int64]) -> Bool? {
            archiveImportResult(LocalDeletedArchiveHistoryImport.restore(records, into: account, recordId: account.id,
                accountPeerId: account.peerId, peerId: peerId, databaseId: "test-db", sequences: sequences, isAllowed: { true }))
        }
        XCTAssertEqual(restore([record(12, "old"), record(12, "new"), record(11, "stale")], sequences: [1, 2, 3]), true)
        XCTAssertEqual(restore([record(12, "newest"), record(11, "staler")], sequences: [4, 5]), true)
        let messages = archiveImportResult(account.postbox.transaction { transaction in
            (transaction.getMessage(liveId), transaction.getMessage(archivedId))
        })
        XCTAssertEqual(messages?.0?.text, "Live")
        XCTAssertEqual(messages?.1?.text, "newest")
    }

    func testLocalArchiveRestoresPhotoWithoutOverwritingLiveMessages() throws {
        let directory = try archiveFixtureDirectory()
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
        let directory = try archiveFixtureDirectory()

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
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let peer = user(peerId, name: "Peer")
        let liveId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 20)
        let archivedId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 21)
        let attachmentOnlyId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 22)
        let unknownId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 23)
        let realCaptionId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 24)
        let placeholderLikeCaptionId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 25)
        let descriptor = DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 10, width: 64, height: 32)
        let _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer], update: { _, updated in updated })
            _ = transaction.addMessages([StoreMessage(id: liveId, customStableId: nil, globallyUniqueId: nil, groupingKey: nil,
                threadId: nil, timestamp: 100, flags: [.Incoming], tags: [], globalTags: [], localTags: [],
                forwardInfo: nil, authorId: peerId, text: "Live", attributes: [], media: [])], location: .Random)
        })
        let original = DocumentRelayArchiveMessage(messageId: archivedId.id, text: "Archived caption", senderId: 42, date: 101, outgoing: false)
        let page = DocumentRelayArchivePage(messages: [original,
            .init(messageId: attachmentOnlyId.id, text: "", senderId: 42, date: 102, outgoing: false, media: descriptor),
            .init(messageId: unknownId.id, text: "", senderId: 42, date: 103, outgoing: false),
            .init(messageId: realCaptionId.id, text: DeletedArchiveHistoryImport.placeholderText, senderId: 42, date: 104, outgoing: false),
            .init(messageId: placeholderLikeCaptionId.id, text: "[Photo]", senderId: 42, date: 105, outgoing: false),
            .init(messageId: liveId.id, text: "", senderId: 42, date: 100, outgoing: false),
        ], hasMore: false, nextOffset: 6)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restore(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), true)
        let beforeMedia = archiveImportResult(account.postbox.transaction { transaction in
            [attachmentOnlyId, unknownId].map { transaction.getMessage($0) }
        })
        XCTAssertFalse(DeletedArchiveHistoryImport.placeholderText.isEmpty)
        XCTAssertTrue(beforeMedia?.allSatisfy { $0?.text == DeletedArchiveHistoryImport.placeholderText && $0?.media.isEmpty == true } == true)
        XCTAssertTrue(beforeMedia?.allSatisfy { $0?.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true } == true } == true)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreFoundCount(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), 0)
        let recoveredText = DocumentRelayArchivePage(messages: [
            .init(messageId: unknownId.id, text: "Recovered text", senderId: 42, date: 103, outgoing: false),
            .init(messageId: liveId.id, text: "Stale text", senderId: 42, date: 100, outgoing: false),
        ], hasMore: false, nextOffset: 2)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restore(recoveredText, into: account, recordId: account.id,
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
        XCTAssertEqual(attach(realCaptionId, text: "", allowed: true), true)
        XCTAssertEqual(attach(placeholderLikeCaptionId, text: "", allowed: true), true)
        let messages = archiveImportResult(account.postbox.transaction { transaction in
            [liveId, archivedId, attachmentOnlyId, unknownId, realCaptionId, placeholderLikeCaptionId].map { transaction.getMessage($0) }
        })
        XCTAssertEqual(messages?[0]?.text, "Live")
        XCTAssertTrue(messages?[0]?.media.isEmpty == true)
        XCTAssertEqual(messages?[1]?.text, "Archived caption")
        XCTAssertEqual(messages?[1]?.timestamp, 101)
        XCTAssertTrue(messages?[1]?.media.first is TelegramMediaImage)
        XCTAssertTrue(messages?[2]?.isLocallyDeleted == true)
        XCTAssertTrue(messages?[2]?.media.first is TelegramMediaImage)
        XCTAssertEqual(messages?[2]?.text, "")
        XCTAssertFalse(messages?[2]?.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true } ?? true)
        XCTAssertEqual(messages?[3]?.text, "Recovered text")
        XCTAssertFalse(messages?[3]?.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true } ?? true)
        XCTAssertEqual(messages?[4]?.text, DeletedArchiveHistoryImport.placeholderText)
        XCTAssertEqual(messages?[5]?.text, "[Photo]")
        XCTAssertTrue(messages?[5]?.media.first is TelegramMediaImage)
    }

    func testArchivedServerMediaOnlyAdvancesWithinTheSameSource() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let peer = user(peerId, name: "Peer")
        let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 70)
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer], update: { _, updated in updated })
        })
        let first = DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 10,
            revision: String(repeating: "a", count: 32), source: String(repeating: "b", count: 32), generation: 1)
        let second = DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 10,
            revision: String(repeating: "c", count: 32), source: String(repeating: "b", count: 32), generation: 2)
        let foreign = DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 10,
            revision: String(repeating: "d", count: 32), source: String(repeating: "e", count: 32), generation: 3)
        let page = DocumentRelayArchivePage(messages: [.init(messageId: id.id, text: "", senderId: 42, date: 101, outgoing: false, media: first)], hasMore: false, nextOffset: 1)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restore(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), true)
        func attach(_ descriptor: DocumentRelayArchiveMedia) -> Bool? {
            let resource = RemoteDeletedArchiveMedia.resource(for: id.id, account: account, peerId: peerId, size: descriptor.size, identitySuffix: descriptor.cacheIdentitySuffix)
            let media = RemoteDeletedArchiveMedia.build(descriptor, resource: resource)
            let message = DocumentRelayArchiveMessage(messageId: id.id, text: "", senderId: 42, date: 101, outgoing: false, media: descriptor)
            return archiveImportResult(DeletedArchiveHistoryImport.restoreMedia(message, descriptor: descriptor, media: media,
                resourceId: resource.id, into: account, recordId: account.id, accountPeerId: account.peerId,
                peerId: peerId, contentSettings: .default, isAllowed: { true }))
        }
        XCTAssertEqual(attach(first), true)
        XCTAssertEqual(attach(second), true)
        XCTAssertEqual(attach(first), false)
        XCTAssertEqual(attach(foreign), false)
        let result = archiveImportResult(account.postbox.transaction { $0.getMessage(id) })
        let marker = result??.attributes.compactMap { $0 as? DeletedMessageAttribute }.first
        XCTAssertEqual(marker?.serverMediaSource, second.source)
        XCTAssertEqual(marker?.serverMediaGeneration, second.generation)
        XCTAssertEqual(marker?.serverMediaRevision, second.revision)
        let resource = RemoteDeletedArchiveMedia.resource(for: id.id, account: account, peerId: peerId, size: second.size, identitySuffix: second.cacheIdentitySuffix)
        XCTAssertTrue(result??.media.contains { ($0 as? TelegramMediaFile)?.resource.id == resource.id } == true)
    }

    func testRelayArchiveSkipsScheduledTimestampsForTextAndMedia() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let peer = user(peerId, name: "Peer")
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer], update: { _, updated in updated })
            transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in
                CachedUserData().withUpdatedAutoremoveTimeout(.known(nil))
            })
        })

        let descriptor = DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 10, width: 64, height: 32)
        let scheduled = DocumentRelayArchiveMessage(messageId: 51, text: "", senderId: 42, date: scheduleWhenOnlineTimestamp,
                                                    outgoing: false, media: descriptor)
        let page = DocumentRelayArchivePage(messages: [
            scheduled,
            .init(messageId: 52, text: "Reserved", senderId: 42, date: Int32.max, outgoing: false),
            .init(messageId: 53, text: "Restorable", senderId: 42, date: 100, outgoing: false),
        ], hasMore: false, nextOffset: 3)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreFoundCount(page, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, contentSettings: .default, isAllowed: { true })), 1)

        let resource = RemoteDeletedArchiveMedia.resource(for: scheduled.messageId, account: account, peerId: peerId, size: descriptor.size)
        let media = RemoteDeletedArchiveMedia.build(descriptor, resource: resource)
        XCTAssertEqual(archiveImportResult(DeletedArchiveHistoryImport.restoreMedia(scheduled, descriptor: descriptor, media: media,
            resourceId: resource.id, into: account, recordId: account.id, accountPeerId: account.peerId, peerId: peerId,
            contentSettings: .default, isAllowed: { true })), true)
        let restored = archiveImportResult(account.postbox.transaction { transaction in
            (51 ... 53).map { transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: $0))?.text }
        })
        XCTAssertEqual(restored, [nil, nil, "Restorable"])
    }

    func testLocalArchiveSkipsScheduledRecordsBeforeDeduplication() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let peer = user(peerId, name: "Peer")
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer], update: { _, updated in updated })
        })

        let eligible = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 51)
        let scheduledCloud = MessageId(peerId: peerId, namespace: Namespaces.Message.ScheduledCloud, id: 52)
        let scheduledLocal = MessageId(peerId: peerId, namespace: Namespaces.Message.ScheduledLocal, id: 53)
        func record(_ id: MessageId, date: Int32, text: String) -> MessageSavingRecord {
            .init(id: text, accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(), messageId: id.id,
                  namespace: id.namespace, date: date, authorId: peerId.toInt64(), authorName: "Peer",
                  text: text, kind: .deleted, savedAt: 100, topicId: 0)
        }
        let records = [
            record(eligible, date: 100, text: "Restorable"),
            record(scheduledCloud, date: 101, text: "Scheduled on server"),
            record(eligible, date: scheduleWhenOnlineTimestamp, text: "Reserved date"),
            record(scheduledLocal, date: 101, text: "Scheduled locally"),
        ]
        XCTAssertEqual(archiveImportResult(LocalDeletedArchiveHistoryImport.restore(records, into: account, recordId: account.id,
            accountPeerId: account.peerId, peerId: peerId, databaseId: "run", sequences: [11, 12, 13, 14],
            isAllowed: { true })), true)
        let restored = archiveImportResult(account.postbox.transaction { transaction in
            let message = transaction.getMessage(eligible)
            let mark = message?.attributes.compactMap { $0 as? DeletedMessageAttribute }.first
            return (message?.text, mark?.localArchiveSequence, transaction.getMessage(scheduledCloud), transaction.getMessage(scheduledLocal))
        })
        XCTAssertEqual(restored?.0, "Restorable")
        XCTAssertEqual(restored?.1, 11)
        XCTAssertNil(restored?.2)
        XCTAssertNil(restored?.3)
    }

    func testCleanupRemovesOnlyRestoredSentinelsFromTheSpecifiedCloudHistory() throws {
        let directory = try archiveFixtureDirectory()
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let otherId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(43))
        let peer = user(peerId, name: "Peer")
        let other = user(otherId, name: "Other")
        let placeholder = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 1)
        let resolved = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: Int32.max - 1)
        let lastId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: Int32.max)
        let earlier = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 2)
        let unmarked = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 3)
        let scheduled = MessageId(peerId: peerId, namespace: Namespaces.Message.ScheduledCloud, id: 4)
        let unrelated = MessageId(peerId: otherId, namespace: Namespaces.Message.Cloud, id: 5)
        let archive = DeletedMessageAttribute(date: 100, isSafeForMacHistory: true)
        let archivePlaceholder = DeletedMessageAttribute(date: 100, isSafeForMacHistory: true, isArchivePlaceholder: true)
        func message(_ id: MessageId, date: Int32, attributes: [MessageAttribute]) -> StoreMessage {
            StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                         timestamp: date, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil,
                         authorId: id.peerId, text: "Example", attributes: attributes, media: [])
        }
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer, other], update: { _, updated in updated })
            _ = transaction.addMessages([
                message(placeholder, date: scheduleWhenOnlineTimestamp, attributes: [archivePlaceholder]),
                message(resolved, date: Int32.max, attributes: [archive]),
                message(lastId, date: Int32.max, attributes: [archive]),
                message(earlier, date: scheduleWhenOnlineTimestamp - 1, attributes: [archive]),
                message(unmarked, date: scheduleWhenOnlineTimestamp, attributes: []),
                message(scheduled, date: scheduleWhenOnlineTimestamp, attributes: [archive]),
                message(unrelated, date: scheduleWhenOnlineTimestamp, attributes: [archive]),
            ], location: .Random)
        })
        let removed = archiveImportResult(account.postbox.transaction { transaction in
            DeletedArchiveHistoryImport.removeInvalidRestoredMessages(in: transaction, peerId: peerId)
        })
        XCTAssertEqual(removed, 3)
        let remaining = archiveImportResult(account.postbox.transaction { transaction in
            [placeholder, resolved, lastId, earlier, unmarked, scheduled, unrelated].map { transaction.getMessage($0) != nil }
        })
        XCTAssertEqual(remaining, [false, false, false, true, true, true, true])
        XCTAssertEqual(archiveImportResult(account.postbox.transaction {
            DeletedArchiveHistoryImport.removeInvalidRestoredMessages(in: $0, peerId: peerId)
        }), 0)
    }

    func archiveImportResult<T>(_ signal: Signal<T, NoError>, file: StaticString = #filePath, line: UInt = #line) -> T? {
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
