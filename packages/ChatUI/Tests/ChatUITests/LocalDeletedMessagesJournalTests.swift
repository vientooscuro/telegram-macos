import Foundation
import InAppSettings
import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

final class LocalDeletedMessagesJournalTests: XCTestCase {
    func testPersistenceAccountIsolationAndLateMediaPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func record(_ id: String, account: Int64, text: String) -> MessageSavingRecord {
            .init(id: id, accountPeerId: account, peerId: 9, messageId: 7, namespace: 0, date: 100,
                  authorId: nil, authorName: "", text: text, kind: .deleted, savedAt: 101, topicId: 0,
                  mediaPath: nil, mediaKind: .photo)
        }
        let journal = LocalDeletedMessagesJournal()
        journal.start(in: directory)
        journal.append(record("a", account: 1, text: "photo"))
        journal.append(record("b", account: 2, text: "other"))
        journal.updateMediaPath(account: 1, peer: 9, namespace: 0, message: 7, path: "/archive/photo")
        journal.flush()
        XCTAssertEqual(try journal.records(account: 1, peer: 9).get().first?.mediaPath, "/archive/photo")
        XCTAssertNil(try journal.records(account: 2, peer: 9).get().first?.mediaPath)
        XCTAssertTrue(try journal.records(account: 1, peer: 10).get().isEmpty)

        let reopened = LocalDeletedMessagesJournal()
        reopened.start(in: directory)
        XCTAssertEqual(try reopened.records(account: 1, peer: 9).get().first?.mediaPath, "/archive/photo")
        reopened.append(record("duplicate", account: 1, text: "photo"))
        reopened.updateMediaPath(account: 3, peer: 9, namespace: 0, message: 7, path: "/archive/early")
        reopened.append(record("c", account: 3, text: "early"))
        reopened.flush()
        XCTAssertEqual(try reopened.records(account: 1, peer: 9).get().count, 1)
        XCTAssertEqual(try reopened.records(account: 3, peer: 9).get().first?.mediaPath, "/archive/early")
    }

    func testRebuildsAvailablePhotoAndGenericFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        func record(kind: MessageSavingMediaKind?, path: String) -> MessageSavingRecord {
            .init(id: "id", accountPeerId: 1, peerId: 9, messageId: 7, namespace: 0, date: 100,
                  authorId: nil, authorName: "", text: "[Photo]", kind: .deleted, savedAt: 101, topicId: 0,
                  mediaPath: path, mediaKind: kind, mediaWidth: 640, mediaHeight: 480)
        }
        let photo = LocalDeletedArchiveMedia.rebuild(record: record(kind: .photo, path: file.path)) as? TelegramMediaImage
        XCTAssertEqual(photo?.representations.first?.dimensions.width, 640)
        XCTAssertNotNil(LocalDeletedArchiveMedia.rebuild(record: record(kind: nil, path: file.path)) as? TelegramMediaFile)
        XCTAssertNil(LocalDeletedArchiveMedia.rebuild(record: record(kind: .photo, path: file.path + ".missing")))
    }
}
