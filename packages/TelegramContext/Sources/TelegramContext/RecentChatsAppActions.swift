import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore

public extension AppAction where Input == Void, Output == Bool {
    static var recentChatsAppUnlocked: Self { .init("recentChats.appUnlocked") }
}

public extension AppAction where Input == Void, Output == Signal<Bool, NoError> {
    static var recentChatsAppLockChanges: Self { .init("recentChats.appLockChanges") }
}

public struct RecentChatsAccess {
    private let session: ArchiveLockSession
    private let generation: UInt64
    private let accountId: AccountRecordId
    private var scopeToken: String?
    private var permitsScope: (() -> Bool)?
    private var permitsPeer: ((PeerId) -> Bool)?
    private var scopeChanges: Signal<UInt64, NoError>?

    private init(session: ArchiveLockSession, generation: UInt64, accountId: AccountRecordId) {
        self.session = session
        self.generation = generation
        self.accountId = accountId
    }

    public var token: String { "\(session.identity.uuidString)|\(generation)|\(scopeToken ?? "unscoped")" }

    func scoped(token: String, changes: Signal<UInt64, NoError>, permits: @escaping () -> Bool, permitsPeer: @escaping (PeerId) -> Bool) -> RecentChatsAccess {
        var copy = self
        copy.scopeToken = token
        copy.permitsScope = permits
        copy.permitsPeer = permitsPeer
        copy.scopeChanges = changes
        return copy
    }

    public static func capture(context: any AccountContextProtocol) -> RecentChatsAccess? {
        guard FastSettings.recentChatsMenu, context.isCurrent, !context.isSupport, !context.isExternal,
              AppActions.perform(.recentChatsAppUnlocked, context) == true, !context.isFrozen,
              let session = AppActions.perform(.archiveLockSession, context) else { return nil }
        let state = session.state
        guard RecentChatsAccessPolicy.allows(status: state.status(context.account.id), expectedGeneration: state.generation, currentGeneration: state.generation) else { return nil }
        return RecentChatsAccess(session: session, generation: state.generation, accountId: context.account.id)
    }

    public func allows(peerId: PeerId) -> Bool { permitsPeer?(peerId) == true }

    public func changes(context: any AccountContextProtocol, peerId: PeerId) -> Signal<Bool, NoError> {
        guard let scopeChanges else { return .single(false) }
        return scopeChanges |> deliverOnMainQueue |> map { [weak context] _ in
            guard let context else { return false }
            return self.isValid(context: context) && self.allows(peerId: peerId)
        }
    }

    public func isValidSession() -> Bool {
        guard permitsScope?() != false else { return false }
        let state = session.state
        return RecentChatsAccessPolicy.allows(status: state.status(accountId), expectedGeneration: generation, currentGeneration: state.generation)
    }

    public func isValid(context: any AccountContextProtocol) -> Bool {
        guard FastSettings.recentChatsMenu, context.isCurrent, !context.isSupport, !context.isExternal,
              AppActions.perform(.recentChatsAppUnlocked, context) == true, !context.isFrozen,
              context.account.id == accountId,
              let current = AppActions.perform(.archiveLockSession, context), current === session else { return false }
        return isValidSession()
    }

}

public extension AppAction where Input == (RecentChatLocation, RecentChatsAccess), Output == Void {
    static var openRecentChat: Self { .init("recentChats.open") }
}

public func canShowRecentChats(context: any AccountContextProtocol) -> Bool {
    RecentChatsAccess.capture(context: context) != nil
}
