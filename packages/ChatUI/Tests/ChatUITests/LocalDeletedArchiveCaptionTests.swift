import Foundation
import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testLateLocalMediaClearsOnlySyntheticCaptionOfSameEvent() throws {
        let directory = try archiveFixtureDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("photo.bin")
        try Data([1, 2, 3]).write(to: file)
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
        })
        func record(_ id: Int32, synthetic: Bool) -> MessageSavingRecord {
            MessageSavingRecord(id: "\(id)", accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(),
                                messageId: id, namespace: Namespaces.Message.Cloud, date: 100,
                                authorId: peerId.toInt64(), authorName: "Peer", text: "[Photo]", kind: .deleted,
                                savedAt: 101, topicId: 0, mediaKind: .photo, mediaWidth: 640, mediaHeight: 480,
                                isSyntheticText: synthetic)
        }
        let records = [record(1, synthetic: true), record(2, synthetic: false)]
        func restore(_ records: [MessageSavingRecord]) -> Bool? {
            archiveImportResult(LocalDeletedArchiveHistoryImport.restore(records, into: account, recordId: account.id,
                accountPeerId: account.peerId, peerId: peerId, databaseId: "db", sequences: [1, 2], isAllowed: { true }))
        }
        XCTAssertEqual(restore(records), true)
        XCTAssertEqual(restore(records), true)
        XCTAssertEqual(restore(records.map { $0.withMediaPath(file.path) }), true)
        let messages = try XCTUnwrap(archiveImportResult(account.postbox.transaction { transaction in
            (1...2).map { transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: Int32($0))) }
        }))
        XCTAssertEqual(messages[0]?.text, "")
        XCTAssertEqual(messages[1]?.text, "[Photo]")
        XCTAssertTrue(messages.allSatisfy { $0?.media.first is TelegramMediaImage })
        XCTAssertFalse(messages[0]?.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true } ?? true)
    }

    func testLocalRestorePreservesLegacyCaptionsAndRemovesOnlyKnownSyntheticText() throws {
        let directory = try archiveFixtureDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("photo.bin")
        try Data([1, 2, 3]).write(to: file)
        let account = try openAccount(at: directory.appendingPathComponent("account").path).account
        let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(peerId, name: "Peer")
        _ = archiveImportResult(account.postbox.transaction { transaction in
            transaction.updatePeersInternal([person], update: { _, updated in updated })
        })
        let captions = ["[Photo]", "[Video]", "[Sticker]", "[Photo]"]
        let records = captions.enumerated().map { index, caption in
            MessageSavingRecord(id: "\(index)", accountPeerId: account.peerId.toInt64(), peerId: peerId.toInt64(),
                                messageId: Int32(index + 1), namespace: Namespaces.Message.Cloud, date: 100,
                                authorId: peerId.toInt64(), authorName: "Peer", text: caption, kind: .deleted,
                                savedAt: 101, topicId: 0, mediaPath: file.path, mediaKind: .photo,
                                mediaWidth: 640, mediaHeight: 480, isSyntheticText: index == 3)
        }
        XCTAssertEqual(archiveImportResult(LocalDeletedArchiveHistoryImport.restore(records, into: account,
            recordId: account.id, accountPeerId: account.peerId, peerId: peerId, isAllowed: { true })), true)
        let messages = try XCTUnwrap(archiveImportResult(account.postbox.transaction { transaction in
            (1...4).map { transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: Int32($0))) }
        }))
        XCTAssertEqual(messages.map { $0?.text }, ["[Photo]", "[Video]", "[Sticker]", ""])
        XCTAssertTrue(messages.allSatisfy { $0?.media.first is TelegramMediaImage })
    }
}
