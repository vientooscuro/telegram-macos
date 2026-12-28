import ChatCore
import ChatHistoryModel
import Foundation
import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testHistoryOnlyShowsEligibleDeletedMessagesAfterOptIn() {
        let id = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(2))
        let peer = user(id, name: "Sender")
        let safe = DeletedMessageAttribute(date: 1_800_001_000, isSafeForMacHistory: true)
        let legacy = DeletedMessageAttribute(date: 1_800_001_000)
        let messages = [
            bubbleMessage(id: 1, flags: [.Incoming], peer: peer, author: peer, media: []),
            bubbleMessage(id: 2, flags: [.Incoming], peer: peer, author: peer, media: [], attributes: [safe]),
            bubbleMessage(id: 3, flags: [.Incoming], peer: peer, author: peer, media: [], attributes: [legacy]),
            bubbleMessage(id: 4, flags: [.Incoming, .CopyProtected], peer: peer, author: peer, media: [], attributes: [safe]),
            bubbleMessage(id: 5, flags: [.Incoming], peer: peer, author: peer, media: [], attributes: [
                safe, AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)
            ])
        ].map { $0.withUpdatedText("Message") }
        let entries = messages.map {
            MessageHistoryEntry(message: $0, isRead: true, location: nil, monthLocation: nil, attributes: .init(authorIsContact: false))
        }
        func shownIds(enabled: Bool) -> Set<Int32> {
            let rows = messageEntries(entries, location: .peer(id), showsLocallyDeletedMessages: enabled)
            return Set(rows.flatMap(\.messages).map { $0.id.id })
        }
        XCTAssertEqual(shownIds(enabled: false), [1])
        XCTAssertEqual(shownIds(enabled: true), [1, 2, 3, 4, 5])
        XCTAssertFalse(chatHistoryCanSelect(messages[1]))
    }
}
