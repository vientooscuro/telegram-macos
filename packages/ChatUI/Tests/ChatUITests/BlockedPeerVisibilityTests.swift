import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import ChatUI

final class BlockedPeerVisibilityTests: XCTestCase {
    func testSnapshotsStayAccountScopedAndToggleImmediately() {
        let owner = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(901))
        let otherOwner = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(902))
        let blocked = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(903))
        let previous = ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled
        defer {
            ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled = previous
            ForkBlockedPeersFilter.update(accountPeerId: owner, peerIds: [])
            ForkBlockedPeersFilter.update(accountPeerId: otherOwner, peerIds: [])
        }
        ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled = false
        ForkBlockedPeersFilter.update(accountPeerId: owner, peerIds: [owner, blocked])
        ForkBlockedPeersFilter.update(accountPeerId: otherOwner, peerIds: [])
        var observed: [Set<PeerId>] = []
        let disposable = BlockedPeerVisibility.changed(accountPeerId: owner).start(next: { observed.append($0) })
        defer { disposable.dispose() }
        XCTAssertEqual(observed.last, [])
        ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled = true
        XCTAssertTrue(BlockedPeerVisibility.hides(blocked, accountPeerId: owner))
        XCTAssertFalse(BlockedPeerVisibility.hides(owner, accountPeerId: owner))
        XCTAssertFalse(BlockedPeerVisibility.hides(blocked, accountPeerId: otherOwner))
        XCTAssertEqual(observed.last, [owner, blocked])
        ForkBlockedPeersFilter.update(accountPeerId: owner, peerIds: [])
        XCTAssertEqual(observed.last, [])
        ForkBlockedPeersFilter.update(accountPeerId: owner, peerIds: [blocked])
        ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled = false
        XCTAssertEqual(observed.last, [])
        XCTAssertFalse(BlockedPeerVisibility.hides(blocked, accountPeerId: owner))
    }
}
