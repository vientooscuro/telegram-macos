import Postbox
import SwiftSignalKit
import TelegramCore

public enum BannedChatRetention {
    public static var changed: Signal<Bool, NoError> {
        ForkChatDiagnosticPreference.changed |> map { $0.contains(.keepBannedChats) } |> distinctUntilChanged
    }

    public static func isBanned(_ peer: Peer?) -> Bool {
        switch peer {
        case let group as TelegramGroup: return group.membership == .Removed
        case let channel as TelegramChannel: return channel.participationStatus == .kicked
        default: return false
        }
    }

    public static func shouldClose(previous: Peer?, current: Peer?, keepsBannedChats: Bool) -> Bool {
        guard !keepsBannedChats, let previous, let current, previous.id == current.id else { return false }
        return !isBanned(previous) && isBanned(current)
    }
}
