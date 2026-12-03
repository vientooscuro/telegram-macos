import Foundation
import InAppSettings
import XCTest

final class RecentChatHistoryTests: XCTestCase {
    func testRecencyIsTrackedPerChatAndTopic() throws {
        var history = RecentChatHistory()
        let room = RecentChatLocation(peerId: 30, threadId: nil)
        let firstTopic = RecentChatLocation(peerId: 30, threadId: 10)
        let secondTopic = RecentChatLocation(peerId: 30, threadId: 11)
        history.record(room)
        history.record(firstTopic)
        history.record(secondTopic)
        history.record(firstTopic)
        XCTAssertEqual(history.items, [firstTopic, secondTopic, room])
        XCTAssertEqual(try JSONDecoder().decode(RecentChatHistory.self, from: JSONEncoder().encode(history)), history)
    }

    func testHistoryKeepsOnlyFiftyEntriesAndCanBeCleared() {
        var history = RecentChatHistory()
        for id in 1...51 {
            history.record(RecentChatLocation(peerId: Int64(id), threadId: nil))
        }
        XCTAssertEqual(history.items.count, 50)
        XCTAssertEqual(history.items.first?.peerId, 51)
        XCTAssertEqual(history.items.last?.peerId, 2)
        history.clear()
        XCTAssertTrue(history.items.isEmpty)
    }
}
