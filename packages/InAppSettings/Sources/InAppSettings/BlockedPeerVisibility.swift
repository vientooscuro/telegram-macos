import Postbox
import SwiftSignalKit
import TelegramCore

public enum BlockedPeerVisibility {
    public static func changed(accountPeerId: PeerId) -> Signal<Set<PeerId>, NoError> {
        let enabled = ForkChatDiagnosticPreference.changed
        |> map { $0.contains(.hideBlockedMessages) }
        |> distinctUntilChanged
        return combineLatest(enabled, ForkBlockedPeersFilter.updates)
        |> map { enabled, _ in
            enabled ? ForkBlockedPeersFilter.snapshot(accountPeerId: accountPeerId).peerIds : []
        }
        |> distinctUntilChanged
    }

    public static func hides(_ peerId: PeerId, accountPeerId: PeerId, blocked: Set<PeerId>) -> Bool {
        peerId != accountPeerId && blocked.contains(peerId)
    }

    public static func hides(_ peerId: PeerId, accountPeerId: PeerId) -> Bool {
        ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled && peerId != accountPeerId
            && ForkBlockedPeersFilter.contains(accountPeerId: accountPeerId, peerId: peerId)
    }
}
