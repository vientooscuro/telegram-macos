import InAppSettings
import XCTest

final class AccountsLimitTests: XCTestCase {
    func testAccountLimitIsIndependentOfPremium() {
        for count in [0, 2, 3, 4, 499, 500, 501] {
            XCTAssertEqual(canAddAccount(recordCount: count), count < 500)
            for premium in [false, true] {
                XCTAssertEqual(canAddAccount(count: count, premium: premium), count < 500)
            }
        }
    }
}
