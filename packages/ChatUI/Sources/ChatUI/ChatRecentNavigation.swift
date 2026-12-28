import Foundation
import PlatformServices
import ChatCore
import ChatModeTypes
import InputDataUI
import LoomUI
import TelegramHelpers
import HiddenChats
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

private let recentChatRecordSequencer = RecentChatRecordSequencer()

extension ChatController {
    func bindHeaderPreferences() {
        let header = genericView.bubblesView
        header.phoneTitle = { [weak self] user, contact in
            guard let self, let number = ChatHeaderPhoneTitle.override(phone: user.phone,
                hasName: [user.firstName, user.lastName].contains { $0?.isEmpty == false },
                isContact: contact, isSupport: user.flags.contains(.isSupport), isBot: user.botInfo != nil,
                hidesPhone: ForkChatDiagnosticPreference.hidePhoneNumberInChatTitle.isEnabled) else { return nil }
            return number.isEmpty ? "" : formatPhoneNumber(context: self.context, number: number)
        }
        let options: Set<ForkChatDiagnosticPreference> = [.hidePremiumStatuses, .hideVerification, .hidePhoneNumberInChatTitle, .exactLastSeen, .relativeLastSeen]
        show(ForkChatDiagnosticPreference.changed |> map { $0.intersection(options) } |> distinctUntilChanged) { chat, _ in
            chat.genericView.bubblesView.updatePresentation(chat.chatInteraction.presentation, force: true)
        }
    }

    private func recentChatsScope() -> RecentChatsAccessScope<HiddenChatsVisibility> {
        let hidden = HiddenChatsContext.context(for: context.account)
        return RecentChatsAccessScope(context: context, visibility: hidden.visibilityWhenLoaded, permitsVisibility: { !$0.isPrivate })
    }

    private var recentChatLocation: RecentChatLocation? {
        guard mode == .history || mode.threadMode != nil,
              !mode.isSavedMessagesThread, !mode.isSavedMode,
              chatLocation.peerId.namespace != Namespaces.Peer.SecretChat else { return nil }
        let threadId = chatLocation.threadMessage.flatMap { $0.isForumPost ? $0.threadId : nil }
        return RecentChatLocation(peerId: chatLocation.peerId.toInt64(), threadId: threadId)
    }

    func recordRecentChat() {
        let scope = recentChatsScope()
        guard let initialAccess = RecentChatsAccess.capture(context: context), !context.sharedContext.lockState.isLocked, let location = recentChatLocation,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded,
              !visibility.isPrivate, visibility.isVisible(chatLocation.peerId) else { return }
        let accountId = context.account.id.int64
        let event = recentChatRecordSequencer.begin(accountId: accountId)
        _ = (combineLatest(scope.ready, scope.cancelled) |> filter { $0.0 || $0.1 } |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak context] ready, cancelled in
            guard ready, !cancelled, let context, initialAccess.isValid(context: context), let access = scope.capture(context: context), access.allows(peerId: PeerId(location.peerId)) else {
                recentChatRecordSequencer.resolve(accountId: accountId, id: event, operation: nil)
                return
            }
            recentChatRecordSequencer.resolve(accountId: accountId, id: event, operation: { [weak context] done in
                guard let context, access.isValid(context: context), access.allows(peerId: PeerId(location.peerId)) else { done(); return }
                _ = (RecentChatHistoryStore.update(postbox: context.account.postbox) { [weak context] history in
                    guard let context, access.isValidSession(), access.allows(peerId: PeerId(location.peerId)),
                          let current = HiddenChatsContext.context(for: context.account).currentIfLoaded,
                          !current.isPrivate, current.isVisible(PeerId(location.peerId)) else { return }
                    history.record(location)
                } |> deliverOnMainQueue).startStandalone(completed: done)
            })
        })
    }

    func showRecentChatsMenu(view: PlatformHost, event: PlatformInputEvent) {
        let scope = recentChatsScope()
        guard let initialAccess = RecentChatsAccess.capture(context: context) else { return }
        _ = (scope.ready |> filter { $0 } |> take(1) |> timeout(2.0, queue: .mainQueue(), alternate: .single(false)) |> deliverOnMainQueue).startStandalone(next: { [weak self, weak view] ready in
            guard ready, let self, let view, initialAccess.isValid(context: self.context), let access = scope.capture(context: self.context) else { return }
            self.showRecentChatsMenu(view: view, event: event, scope: scope, access: access)
        })
    }

    private func showRecentChatsMenu(view: PlatformHost, event: PlatformInputEvent, scope: RecentChatsAccessScope<HiddenChatsVisibility>, access: RecentChatsAccess) {
        guard let current = recentChatLocation, !context.sharedContext.lockState.isLocked,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded, !visibility.isPrivate else { return }
        let postbox = context.account.postbox
        guard let protected = AppActions.perform(.archiveLockProtectedPeers, context) else { return }
        let rows = combineLatest(RecentChatHistoryStore.history(postbox: postbox), protected)
        |> take(1)
        |> mapToSignal { history, protected in
            RecentChatHistoryStore.rows(postbox: postbox, locations: history.items.filter { $0 != current }, excluding: visibility.hiddenPeerIds.union(protected))
        }
        _ = (rows |> deliverOnMainQueue).startStandalone(next: { [weak self, weak view] rows in
            guard let self, let view, view.hostWindow != nil, !rows.isEmpty, self.navigationController?.controller === self.page,
                  access.isValid(context: self.context), !self.context.sharedContext.lockState.isLocked,
                  let current = HiddenChatsContext.context(for: self.context.account).currentIfLoaded, !current.isPrivate else { return }
            let items = rows.filter { current.isVisible($0.peer.id) && access.allows(peerId: $0.peer.id) }.map { row in
                let name = row.threadTitle.map { "\($0) · \(row.peer.displayTitle)" } ?? row.peer.displayTitle
                return ContextMenuItem(name, handler: { [weak self] in
                    guard let self, access.isValid(context: self.context), access.allows(peerId: row.peer.id) else { return }
                    AppActions.perform(.openRecentChat, self.context, (row.location, access))
                })
            }
            guard !items.isEmpty else { return }
            let clear = ContextMenuItem(L.quickSwitcher.clearRecentChats, handler: { [weak self] in
                guard let self, access.isValid(context: self.context), !self.context.sharedContext.lockState.isLocked else { return }
                _ = RecentChatHistoryStore.update(postbox: postbox) { [weak self] history in
                    guard let self, access.isValidSession(),
                          let current = HiddenChatsContext.context(for: self.context.account).currentIfLoaded, !current.isPrivate else { return }
                    history.clear()
                }.startStandalone()
            }, destructive: true)
            guard let session = AppActions.perform(.archiveLockSession, self.context) else { return }
            let monitor = MetaDisposable()
            let ids = Set(rows.map { $0.peer.id })
            let visibility = HiddenChatsContext.context(for: self.context.account).visibility
            let locked = self.context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged
            let menu = LoomMenuHost.menu(items + [.separator(), clear])
            menu.options.onShow = { [weak self, weak menu] in
                guard let menu else { return }
                guard let self else { menu.closePresentation(); return }
                monitor.set((combineLatest(session.changes, visibility, protected, locked, FastSettings.recentChatsMenuChanged, scope.changes) |> deliverOnMainQueue).start(next: { [weak self, weak menu] _, visibility, protected, locked, enabled, _ in
                    guard let self else { menu?.closePresentation(); return }
                    if locked || !enabled || !access.isValid(context: self.context) || visibility.isPrivate || !ids.isDisjoint(with: visibility.hiddenPeerIds.union(protected)) {
                        menu?.closePresentation()
                    }
                }))
            }
            menu.options.onClose = { monitor.dispose() }
            LoomMenuHost.present(menu, event: event, for: view)
        })
    }
}
