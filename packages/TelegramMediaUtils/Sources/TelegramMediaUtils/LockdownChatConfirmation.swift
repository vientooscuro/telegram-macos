import Localization
import LockdownMode
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

public enum LockdownChatNavigationHooks {
    public static var isOpen: (any AccountContextProtocol, PeerId) -> Bool = { _, _ in false }
}

public func confirmLockdownChatNavigation(context: any AccountContextProtocol, peerId: PeerId, open: @escaping () -> Void) {
    withArchivePeerAccess(context: context, peerId: peerId) {
        if LockdownChatNavigationHooks.isOpen(context, peerId) {
            open()
        } else {
            authorizeLockdownChat(context: context, peerId: peerId, scope: .extended) { confirmed in
                if confirmed { open() }
            }
        }
    }
}

public func confirmLockdownChat(context: any AccountContextProtocol, peerId: PeerId, scope: LockdownMode.Scope = .baseline, canNavigate: @escaping () -> Bool = { true }, navigationValidity: Signal<Bool, NoError>? = nil, bookmarkArchiveGeneration: UInt64? = nil, open: @escaping () -> Void) {
    guard canNavigate() else { return }
    let authorize = {
        guard canNavigate() else { return }
        authorizeLockdownChat(context: context, peerId: peerId, scope: scope, canNavigate: canNavigate, navigationValidity: navigationValidity) { confirmed in
            if confirmed && canNavigate() { open() }
        }
    }
    if let bookmarkArchiveGeneration {
        withBookmarkArchivePeerAccess(context: context, peerId: peerId, generation: bookmarkArchiveGeneration, canNavigate: canNavigate, open: authorize)
    } else if navigationValidity != nil {
        withGuardedArchivePeerAccess(context: context, peerId: peerId, canNavigate: canNavigate, open: authorize)
    } else {
        withArchivePeerAccess(context: context, peerId: peerId, open: authorize)
    }
}

public func confirmLockdownChatSignal(context: any AccountContextProtocol, peerId: PeerId, scope: LockdownMode.Scope = .baseline) -> Signal<Bool, NoError> {
    return Signal { subscriber in
        let cancelled = Atomic(value: false)
        authorizeLockdownChat(context: context, peerId: peerId, scope: scope) { confirmed in
            if !cancelled.with({ $0 }) {
                subscriber.putNext(confirmed)
                subscriber.putCompletion()
            }
        }
        return ActionDisposable { _ = cancelled.swap(true) }
    } |> runOn(.mainQueue())
}

public func authorizeLockdownChat(context: any AccountContextProtocol, peerId: PeerId, scope: LockdownMode.Scope = .baseline, canNavigate: @escaping () -> Bool = { true }, navigationValidity: Signal<Bool, NoError>? = nil, completion: @escaping (Bool) -> Void) {
    guard canNavigate() else { completion(false); return }
    let scope: LockdownMode.Scope = peerId.namespace == Namespaces.Peer.SecretChat ? .extended : scope
    guard peerId != context.peerId, LockdownMode.requiresChatAuthorization(scope: scope) else {
        completion(true)
        return
    }
    if peerId.namespace == Namespaces.Peer.SecretChat {
        _ = (context.account.postbox.transaction { transaction -> PeerId? in
            (transaction.getPeer(peerId) as? TelegramSecretChat)?.regularPeerId
        } |> deliverOnMainQueue).startStandalone(next: { regularPeerId in
            guard let regularPeerId else {
                completion(false)
                return
            }
            authorizeLockdownChat(context: context, peerId: regularPeerId, scope: scope, canNavigate: canNavigate, navigationValidity: navigationValidity, completion: completion)
        })
        return
    }
    guard peerId.namespace == Namespaces.Peer.CloudUser else {
        completion(true)
        return
    }

    let peer = TelegramEngine.EngineData.Item.Peer.Peer(id: peerId)
    let contact = TelegramEngine.EngineData.Item.Peer.IsContact(id: peerId)
    _ = (context.engine.data.get(peer, contact) |> deliverOnMainQueue).startStandalone(next: { peer, isContact in
        guard canNavigate() else { completion(false); return }
        var isBot = false
        if case let .user(user) = peer, user.botInfo != nil {
            isBot = true
        }
        let category: LockdownMode.Category = isBot ? .bots : .nonContactChats
        if isContact && !isBot {
            completion(true)
            return
        }
        let name = peer?._asPeer().displayTitle ?? L.lockdown.chatConfirmationThisPerson
        let title = isBot ? L.lockdown.confirmOpenBotChatTitle : L.lockdown.chatConfirmationOpenNonContactChatTitle
        let information = isBot ? L.lockdown.confirmIsBot(name) : L.lockdown.chatConfirmationNonContactInfo(name)
        let blockedInformation = isBot ? L.lockdown.blockedBots : L.lockdown.blockedNonContactChats
        if let navigationValidity {
            MediaRenderHooks.shared.confirmGuardedLockdownCategory(context.window, category, isBot ? .extended : scope, title, information, L.lockdown.chatConfirmationOpenChat, blockedInformation, true, navigationValidity, completion)
        } else {
            confirmLockdownCategory(for: context.window, category: category, scope: isBot ? .extended : scope, title: title, information: information, action: L.lockdown.chatConfirmationOpenChat, blockedInformation: blockedInformation, completion: completion)
        }
    })
}
