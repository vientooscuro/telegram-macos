import Foundation
import XCTest
@testable import ChatUI

final class LocalMessageBookmarksTests: XCTestCase {
    func testEditsReplaceOnlyTheSameMessageAndKeepOtherChats() throws {
        let first = LocalMessageBookmark.ID(peerId: 17, namespace: 0, messageId: 23)
        let second = LocalMessageBookmark.ID(peerId: 18, namespace: 0, messageId: 23)
        var bookmarks = LocalMessageBookmarks()
        bookmarks.upsert(.init(id: first, threadId: nil, tags: ["first"]))
        bookmarks.upsert(.init(id: second, threadId: nil, tags: []))
        bookmarks.upsert(.init(id: first, threadId: 7, tags: ["edited"]))

        let stored = try JSONEncoder().encode(bookmarks)
        bookmarks = try JSONDecoder().decode(LocalMessageBookmarks.self, from: stored)
        XCTAssertEqual(bookmarks.items.map(\.id), [first, second])
        XCTAssertEqual(bookmarks.items.first?.threadId, 7)
        XCTAssertEqual(bookmarks.items.first?.tags, ["edited"])

        bookmarks.remove(first)
        XCTAssertEqual(bookmarks.items.map(\.id), [second])
    }

    func testTagsSupportTheForkSeparatorsAndKeepUniqueOrder() {
        XCTAssertEqual(LocalMessageBookmarks.tags(in: " work, ideas; work， later；\n ideas\n"), ["work", "ideas", "later"])
        XCTAssertEqual(LocalMessageBookmarks.tags(in: " ,;，；\n"), [])
    }

    func testSnapshotSurvivesStorageAndTagEdits() throws {
        let id = LocalMessageBookmark.ID(peerId: 17, namespace: 0, messageId: 23)
        let snapshot = LocalMessageBookmark.Snapshot(chatTitle: "Chat", text: String(repeating: "🍀", count: 140), messageDate: 12)
        var bookmarks = LocalMessageBookmarks()
        bookmarks.upsert(.init(id: id, threadId: 5, tags: ["old"], snapshot: snapshot))
        bookmarks.upsert(.init(id: id, threadId: 5, tags: ["new"]))

        let stored = try JSONEncoder().encode(bookmarks)
        let decoded = try JSONDecoder().decode(LocalMessageBookmarks.self, from: stored)
        let bookmark = try XCTUnwrap(decoded.items.first)
        XCTAssertEqual(bookmark.snapshot?.chatTitle, "Chat")
        XCTAssertEqual(bookmark.snapshot?.snippet, String(repeating: "🍀", count: 120))
        XCTAssertEqual(bookmark.snapshot?.messageDate, 12)
        XCTAssertEqual(bookmark.tags, ["new"])
    }

    func testDecodesBookmarksCreatedBeforeSnapshotsWereAdded() throws {
        let data = Data(#"{"items":[{"id":{"peerId":17,"namespace":0,"messageId":23},"tags":["old"]}]}"#.utf8)
        let decoded = try JSONDecoder().decode(LocalMessageBookmarks.self, from: data)
        XCTAssertEqual(decoded.items.first?.tags, ["old"])
        XCTAssertNil(decoded.items.first?.snapshot)
    }
}
