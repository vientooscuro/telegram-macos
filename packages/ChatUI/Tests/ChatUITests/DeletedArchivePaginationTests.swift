import DocumentXPC
import XCTest
@testable import ChatUI

final class DeletedArchivePaginationTests: XCTestCase {
    func testAppendingPagesPreservesOrderAndDeduplicatesOverlaps() {
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        XCTAssertEqual(pagination.nextOffset, 0)
        XCTAssertFalse(pagination.hasMore)

        pagination.append(.init(messages: [message(5), message(4)], hasMore: true, nextOffset: 50))
        XCTAssertEqual(pagination.nextOffset, 50)
        XCTAssertTrue(pagination.hasMore)

        pagination.append(.init(messages: [], hasMore: true, nextOffset: 100))
        XCTAssertEqual(pagination.nextOffset, 100)
        XCTAssertEqual(pagination.messages.map(\.messageId), [5, 4])

        pagination.append(.init(messages: [message(4), message(3)], hasMore: false, nextOffset: 102))
        XCTAssertEqual(pagination.messages.map(\.messageId), [5, 4, 3])
        XCTAssertNil(pagination.nextOffset)
        XCTAssertFalse(pagination.hasMore)
    }

    func testClearingAccessDiscardsRowsAndRestartsPaging() {
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        pagination.append(.init(messages: [message(17)], hasMore: true, nextOffset: 50))

        pagination.reset()
        XCTAssertTrue(pagination.messages.isEmpty)
        XCTAssertFalse(pagination.hasLoaded)
        XCTAssertEqual(pagination.nextOffset, 0)

        pagination.append(.init(messages: [message(17)], hasMore: false, nextOffset: 1))
        XCTAssertEqual(pagination.messages.map(\.messageId), [17])
    }

    private func message(_ id: Int32) -> DocumentRelayArchiveMessage {
        return .init(messageId: id, text: "Fixture", senderId: nil, date: id + 1, outgoing: false)
    }
}
