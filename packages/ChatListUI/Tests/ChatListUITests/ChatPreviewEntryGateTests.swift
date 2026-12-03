import XCTest
@testable import ChatListUI

final class ChatPreviewEntryGateTests: XCTestCase {
    func testConfirmationCancellationAndRepeatedClicks() {
        let gate = ChatPreviewEntryGate()
        var opened = 0
        var reply: ((Bool) -> Void)?
        gate.open(requiresConfirmation: true, confirm: { reply = $0 }, perform: { opened += 1 })
        gate.open(requiresConfirmation: true, confirm: { _ in XCTFail("Second alert") }, perform: { opened += 1 })
        XCTAssertEqual(opened, 0)
        let previousReply = reply
        reply?(false)
        XCTAssertEqual(opened, 0)
        gate.open(requiresConfirmation: true, confirm: { reply = $0 }, perform: { opened += 1 })
        previousReply?(true)
        XCTAssertEqual(opened, 0)
        reply?(true)
        reply?(true)
        XCTAssertEqual(opened, 1)
        gate.open(requiresConfirmation: false, confirm: { _ in XCTFail("Unexpected alert") }, perform: { opened += 1 })
        XCTAssertEqual(opened, 2)
    }
}
