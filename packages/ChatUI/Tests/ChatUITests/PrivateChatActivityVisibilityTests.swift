import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class PrivateChatActivityVisibilityTests: XCTestCase {
    func testTogglingRepublishesLatestActivitiesForPrivateChatsOnly() {
        let user = space(Namespaces.Peer.CloudUser, .global)
        let secretChat = space(Namespaces.Peer.SecretChat, .global)
        let group = space(Namespaces.Peer.CloudGroup, .global)
        let channelThread = space(Namespaces.Peer.CloudChannel, .thread(4))
        let activities = ValuePromise([user: 1, secretChat: 2, group: 3, channelThread: 4])
        let setting = ValuePromise(false)
        var snapshots: [[PeerActivitySpace: Int]] = []
        let disposable = PrivateChatActivityVisibility.visible(activities.get(), hidesPrivateChats: setting.get()).start(next: {
            snapshots.append($0)
        })
        defer { disposable.dispose() }

        setting.set(true)
        activities.set([user: 5, secretChat: 6, group: 7, channelThread: 8])
        setting.set(false)

        XCTAssertEqual(snapshots, [
            [user: 1, secretChat: 2, group: 3, channelThread: 4],
            [group: 3, channelThread: 4],
            [group: 7, channelThread: 8],
            [user: 5, secretChat: 6, group: 7, channelThread: 8]
        ])
        XCTAssertFalse(PrivateChatActivityVisibility.showsIndicators(in: user.peerId, hidesPrivateChats: true))
        XCTAssertTrue(PrivateChatActivityVisibility.showsIndicators(in: user.peerId, hidesPrivateChats: false))
    }

    private func space(_ namespace: PeerId.Namespace, _ category: PeerActivitySpace.Category) -> PeerActivitySpace {
        PeerActivitySpace(peerId: PeerId(namespace: namespace, id: ._internalFromInt64Value(1)), category: category)
    }
}
