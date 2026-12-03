import SwiftSignalKit
import XCTest
@testable import CallsUI

final class CallRequestConfirmationTests: XCTestCase {
    func testDisabledOrConfirmedCallStartsOnceAndCancellationDoesNotStart() {
        var requests = 0
        var dialogs = 0
        func run(enabled: Bool, accepted: Bool) {
            let signal: Signal<Int, NoError> = gateCallRequest(isEnabled: enabled, confirm: {
                dialogs += 1
                return .single(accepted)
            }, request: {
                requests += 1
                return .single(1)
            })
            _ = signal.start()
        }
        run(enabled: false, accepted: false)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(dialogs, 0)
        run(enabled: true, accepted: false)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(dialogs, 1)
        run(enabled: true, accepted: true)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(dialogs, 2)
    }
}
