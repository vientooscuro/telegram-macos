import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testRelayDirectPeerSupportsProtectedAndExpiringChats() throws {
        let accountId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(1))
        let personId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(42))
        let person = user(personId, name: "Person")
        let normal = CachedUserData().withUpdatedAutoremoveTimeout(.known(nil))
        func peer(_ data: CachedPeerData?) -> Bool {
            switch DeletedArchiveLoomLibrary.archivePeer(peer: person, cachedData: data, accountPeerId: accountId, contentSettings: .default) {
            case .user(42)?: return true
            default: return false
            }
        }
        XCTAssertTrue(peer(normal))
        XCTAssertTrue(peer(nil))
        XCTAssertTrue(peer(CachedUserData()))
        XCTAssertTrue(peer(normal.withUpdatedFlags([.copyProtectionEnabled])))
        XCTAssertTrue(peer(normal.withUpdatedFlags([.myCopyProtectionEnabled])))
        XCTAssertTrue(peer(normal.withUpdatedAutoremoveTimeout(.known(.init(peerValue: 60)))))
        XCTAssertTrue(peer(normal.withUpdatedIsBlocked(true)))
        guard case .user(42)? = DeletedArchiveLoomLibrary.archivePeer(peer: person, cachedData: normal, accountPeerId: personId, contentSettings: .default) else {
            return XCTFail("Expected the saved messages peer")
        }
    }
}
