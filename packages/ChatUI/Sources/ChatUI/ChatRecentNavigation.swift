import AppKit
import HiddenChats
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils
import TGUIKit

extension ChatController {
    private var recentChatLocation: RecentChatLocation? {
        guard mode == .history || mode.threadMode != nil,
              !mode.isSavedMessagesThread, !mode.isSavedMode,
              chatLocation.peerId.namespace != Namespaces.Peer.SecretChat else { return nil }
        let threadId = chatLocation.threadMessage.flatMap { $0.isForumPost ? $0.threadId : nil }
        return RecentChatLocation(peerId: chatLocation.peerId.toInt64(), threadId: threadId)
    }

    func recordRecentChat() {
        guard canShowRecentChats(context: context), ChatUIHooks.shared.appIsLockedValue() == false, let location = recentChatLocation,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded,
              !visibility.isPrivate, visibility.isVisible(chatLocation.peerId) else { return }
        _ = RecentChatHistoryStore.update(postbox: context.account.postbox) { $0.record(location) }.startStandalone()
    }

    func showRecentChatsMenu(view: NSView, event: NSEvent) {
        guard let current = recentChatLocation, canShowRecentChats(context: context), ChatUIHooks.shared.appIsLockedValue() == false,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded, !visibility.isPrivate else { return }
        let postbox = context.account.postbox
        let protected = AppActions.perform(.archiveLockProtectedPeers, context) ?? .single([])
        let rows = combineLatest(RecentChatHistoryStore.history(postbox: postbox), protected)
        |> take(1)
        |> mapToSignal { history, protected in
            RecentChatHistoryStore.rows(postbox: postbox, locations: history.items.filter { $0 != current }, excluding: visibility.hiddenPeerIds.union(protected))
        }
        _ = (rows |> deliverOnMainQueue).startStandalone(next: { [weak self, weak view] rows in
            guard let self, let view, view.window != nil, !rows.isEmpty, self.navigationController?.controller === self,
                  canShowRecentChats(context: self.context), ChatUIHooks.shared.appIsLockedValue() == false,
                  let current = HiddenChatsContext.context(for: self.context.account).currentIfLoaded, !current.isPrivate else { return }
            let items = rows.filter { current.isVisible($0.peer.id) }.map { row in
                let name = row.threadTitle.map { "\($0) · \(row.peer.displayTitle)" } ?? row.peer.displayTitle
                return ContextMenuItem(name, handler: { [weak self] in
                    guard let self else { return }
                    AppActions.perform(.openRecentChat, self.context, row.location)
                })
            }
            guard !items.isEmpty else { return }
            let clear = ContextMenuItem(L.quickSwitcher.clearRecentChats, handler: { [weak self] in
                guard let self, canShowRecentChats(context: self.context), ChatUIHooks.shared.appIsLockedValue() == false else { return }
                _ = RecentChatHistoryStore.update(postbox: postbox) { $0.clear() }.startStandalone()
            }, itemMode: .destruct)
            ContextMenu.show(items: items + [ContextSeparatorItem(), clear], view: view, event: event)
        })
    }
}
