import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

extension ChatHistoryMediaModeTests {
    func testRelayDirectPeerRequiresResolvedProtectionAndTimer() throws {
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
        XCTAssertFalse(peer(nil))
        XCTAssertFalse(peer(CachedUserData()))
        XCTAssertFalse(peer(normal.withUpdatedFlags([.copyProtectionEnabled])))
        XCTAssertFalse(peer(normal.withUpdatedFlags([.myCopyProtectionEnabled])))
        XCTAssertFalse(peer(normal.withUpdatedAutoremoveTimeout(.known(.init(peerValue: 60)))))
        XCTAssertFalse(peer(normal.withUpdatedIsBlocked(true)))
        XCTAssertNil(DeletedArchiveLoomLibrary.archivePeer(peer: person, cachedData: normal, accountPeerId: personId, contentSettings: .default))
    }
}
