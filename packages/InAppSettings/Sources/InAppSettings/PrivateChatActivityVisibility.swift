import Postbox
import SwiftSignalKit
import TelegramCore

public enum PrivateChatActivityVisibility {
    public static var changed: Signal<Bool, NoError> {
        ForkChatDiagnosticPreference.changed |> map { $0.contains(.hidePrivateChatActivities) } |> distinctUntilChanged
    }

    public static func showsIndicators(in peerId: PeerId, hidesPrivateChats: Bool) -> Bool {
        !hidesPrivateChats || (peerId.namespace != Namespaces.Peer.CloudUser && peerId.namespace != Namespaces.Peer.SecretChat)
    }

    public static func visible<Value>(
        _ activities: Signal<[PeerActivitySpace: Value], NoError>,
        hidesPrivateChats: Signal<Bool, NoError> = changed
    ) -> Signal<[PeerActivitySpace: Value], NoError> {
        combineLatest(activities, hidesPrivateChats)
        |> map { activities, hidesPrivateChats in
            guard hidesPrivateChats else { return activities }
            return activities.filter { showsIndicators(in: $0.key.peerId, hidesPrivateChats: hidesPrivateChats) }
        }
    }
}
