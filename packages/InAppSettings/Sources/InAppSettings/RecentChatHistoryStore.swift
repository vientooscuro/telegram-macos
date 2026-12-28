import Foundation
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore

public extension FastSettings {
    private static let recentChatsMenuValue = ValuePromise(recentChatsMenu, ignoreRepeated: true)

    static var recentChatsMenu: Bool {
        get { UserDefaults.settings.bool(forKey: "kRecentChatsMenu") }
        set {
            UserDefaults.settings.set(newValue, forKey: "kRecentChatsMenu")
            recentChatsMenuValue.set(newValue)
        }
    }

    static var recentChatsMenuChanged: Signal<Bool, NoError> { recentChatsMenuValue.get() }
}

public enum RecentChatHistoryStore {
    public struct Row {
        public let location: RecentChatLocation
        public let peer: Peer
        public let threadTitle: String?
    }

    private static let key = applicationSpecificPreferencesKey(1105)

    public static func history(postbox: Postbox) -> Signal<RecentChatHistory, NoError> {
        return postbox.preferencesView(keys: [key])
        |> map { $0.values[key]?.get(RecentChatHistory.self) ?? RecentChatHistory() }
        |> distinctUntilChanged
    }

    public static func update(postbox: Postbox, _ change: @escaping (inout RecentChatHistory) -> Void) -> Signal<Never, NoError> {
        return postbox.transaction { transaction in
            transaction.updatePreferencesEntry(key: key) { entry in
                let stored = entry?.get(RecentChatHistory.self)
                guard entry == nil || stored != nil else { return entry }
                var history = stored ?? RecentChatHistory()
                change(&history)
                return history == stored ? entry : PreferencesEntry(history)
            }
        }
        |> ignoreValues
    }

    public static func rows(postbox: Postbox, locations: [RecentChatLocation], excluding: Set<PeerId>) -> Signal<[Row], NoError> {
        return postbox.transaction { transaction in
            return locations.prefix(RecentChatHistory.limit).compactMap { location in
                let id = PeerId(location.peerId)
                guard id.namespace != Namespaces.Peer.SecretChat, !excluding.contains(id), let peer = transaction.getPeer(id),
                      (peer as? TelegramUser)?.isDeleted != true else { return nil }
                let threadTitle: String?
                if let threadId = location.threadId {
                    guard let thread = transaction.getMessageHistoryThreadInfo(peerId: id, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
                        return nil
                    }
                    threadTitle = thread.info.title
                } else {
                    threadTitle = nil
                }
                return Row(location: location, peer: peer, threadTitle: threadTitle)
            }
        }
    }
}
