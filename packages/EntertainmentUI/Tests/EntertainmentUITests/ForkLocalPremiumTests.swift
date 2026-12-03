import InAppSettings
import TelegramCore
import XCTest

final class ForkLocalPremiumTests: XCTestCase {
    func testLocalPremiumChangesOnlyEffectiveClientStatus() {
        let previous = ForkLocalPremiumPreference.isEnabled
        defer { ForkLocalPremiumPreference.isEnabled = previous }
        ForkLocalPremiumPreference.isEnabled = false
        XCTAssertFalse(forkEffectiveIsPremium(accountIsPremium: false))
        XCTAssertTrue(forkEffectiveIsPremium(accountIsPremium: true))
        ForkLocalPremiumPreference.isEnabled = true
        XCTAssertTrue(forkEffectiveIsPremium(accountIsPremium: false))
        XCTAssertTrue(forkEffectiveIsPremium(accountIsPremium: true))
        ForkLocalPremiumPreference.isEnabled = false
        XCTAssertFalse(forkEffectiveIsPremium(accountIsPremium: false))
    }
}
