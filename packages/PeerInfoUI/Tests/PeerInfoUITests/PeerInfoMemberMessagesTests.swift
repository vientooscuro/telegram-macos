import XCTest
@testable import PeerInfoUI

final class PeerInfoMemberMessagesTests: XCTestCase {
    func testActionsRespectSettingSelfAndAvailableGroups() {
        XCTAssertFalse(PeerInfoMemberMessagesPolicy.actions(enabled: false, isSelf: false, hasSourceGroup: true, commonGroupCount: 2).here)
        XCTAssertFalse(PeerInfoMemberMessagesPolicy.actions(enabled: true, isSelf: true, hasSourceGroup: true, commonGroupCount: 2).common)
        let result = PeerInfoMemberMessagesPolicy.actions(enabled: true, isSelf: false, hasSourceGroup: true, commonGroupCount: 2)
        XCTAssertTrue(result.here)
        XCTAssertTrue(result.common)
        let noGroups = PeerInfoMemberMessagesPolicy.actions(enabled: true, isSelf: false, hasSourceGroup: false, commonGroupCount: 0)
        XCTAssertFalse(noGroups.here)
        XCTAssertFalse(noGroups.common)
    }

    func testSearchOrdersResultsAndStopsAfterFloodWait() {
        var state = MemberMessageSearchState()
        state.setGroups(3)
        state.append([.init(key: "a", group: "A", timestamp: 1, messageId: 1, text: "one")])
        state.append([.init(key: "b", group: "B", timestamp: 5, messageId: 2, text: "two")])
        XCTAssertEqual(state.messages.map(\.key), ["b", "a"])
        XCTAssertEqual(state.searched, 2)
        XCTAssertFalse(state.finished)
        state.stopOnFloodWait()
        state.append([.init(key: "c", group: "C", timestamp: 10, messageId: 3, text: "ignored")])
        XCTAssertTrue(state.finished)
        XCTAssertTrue(state.floodWait)
        XCTAssertEqual(state.messages.map(\.key), ["b", "a"])
    }
}
