import Foundation
import InAppSettings
import XCTest

final class HiddenAccountsPolicyTests: XCTestCase {
    private let owner = HiddenAccountOwner(accountId: 10, authorizationID: Data(repeating: 1, count: 32))

    func testPreferredAccountFallsBackUntilTheOwnersSpaceIsUnlocked() throws {
        var policy = HiddenAccountsPolicy()
        XCTAssertTrue(policy.setHidden(true, accountId: 20, owner: owner, activeAccountIds: [10, 20, 30]))
        let data = try JSONEncoder().encode(policy)
        XCTAssertEqual(try JSONDecoder().decode(HiddenAccountsPolicy.self, from: data), policy)

        var session = HiddenAccountsSessionState()
        XCTAssertNil(session.preferredAccountId([30, 20, 10], preferred: 20))
        session.updatePolicy(policy)
        XCTAssertEqual(session.preferredAccountId([30, 20, 10], preferred: 20), 10)
        XCTAssertFalse(session.canOpen(20))
        XCTAssertFalse(session.canOpen(20, externally: true))

        session.unlock(owner: HiddenAccountOwner(accountId: 10, authorizationID: Data(repeating: 2, count: 32)))
        XCTAssertFalse(session.canOpen(20))
        session.unlock(owner: owner)
        XCTAssertEqual(session.preferredAccountId([30, 20, 10], preferred: 20), 20)
        XCTAssertFalse(session.canOpen(20, externally: true))
        session.relock()
        XCTAssertFalse(session.canOpen(20))
    }

    func testOwnerCanReleaseItsAccountsAndGrantNeverSurvivesReassignment() {
        var policy = HiddenAccountsPolicy()
        let other = HiddenAccountOwner(accountId: 30, authorizationID: Data(repeating: 3, count: 32))
        let accounts: Set<Int64> = [10, 20, 30]
        XCTAssertTrue(policy.setHidden(true, accountId: 20, owner: owner, activeAccountIds: accounts))
        XCTAssertFalse(policy.setHidden(true, accountId: 20, owner: other, activeAccountIds: accounts))
        XCTAssertFalse(policy.setHidden(true, accountId: 10, owner: other, activeAccountIds: accounts))
        XCTAssertFalse(policy.setHidden(false, accountId: 20, owner: other, activeAccountIds: accounts))

        var session = HiddenAccountsSessionState()
        session.updatePolicy(policy)
        session.unlock(owner: owner)
        XCTAssertTrue(session.canOpen(20))
        policy.release(owner: owner)
        XCTAssertTrue(policy.setHidden(true, accountId: 20, owner: other, activeAccountIds: accounts))
        session.updatePolicy(policy)
        XCTAssertFalse(session.canOpen(20))
        session.updatePolicy(nil)
        XCTAssertFalse(session.canOpen(30))
    }
}
