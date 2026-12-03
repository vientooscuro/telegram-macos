import Foundation
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore

public final class RecentChatsAccessScope<Visibility: Equatable> {
    private struct Identity: Equatable {
        let visibility: Visibility
        let locked: Bool
        let account: AccountRecordId?
        let enabled: Bool
        let archive: ArchiveLockSession.State?
        let frozen: Bool
        let protectedPeers: Set<PeerId>
    }

    private struct PendingIdentity: Equatable {
        let visibility: Visibility
        let locked: Bool
        let account: AccountRecordId?
        let enabled: Bool
        let archive: ArchiveLockSession.State?
        let frozen: Bool
    }

    private let id = UUID()
    private let state = Atomic(value: RecentChatsEpoch<Identity>())
    private let observation = MetaDisposable()
    private let pendingObservation = MetaDisposable()
    private let cancellation = ValuePromise(false, ignoreRepeated: true)
    private let updates = ValuePromise<UInt64>(0, ignoreRepeated: true)
    private let readiness = ValuePromise(false, ignoreRepeated: true)

    public init(context: any AccountContextProtocol, visibility: Signal<Visibility, NoError>, permitsVisibility: @escaping (Visibility) -> Bool) {
        let accountId = context.account.id
        let session = AppActions.perform(.archiveLockSession, context)
        let state = self.state
        let locked = AppActions.perform(.recentChatsAppLockChanges, context) ?? .single(true)
        let selected = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
        let archive: Signal<ArchiveLockSession.State?, NoError> = session.map { $0.changes |> map(Optional.some) } ?? .single(nil)
        let key = PreferencesKeys.appConfiguration
        let frozen = context.account.postbox.preferencesView(keys: [key]) |> map { view in
            let configuration = view.values[key]?.get(AppConfiguration.self) ?? .defaultValue
            return configuration.getGeneralValue("freeze_since_date", orElse: 0) != 0
        } |> distinctUntilChanged
        let protected = AppActions.perform(.archiveLockProtectedPeers, context)
        let compatible = !context.isSupport && !context.isExternal
        let updates = self.updates
        let readiness = self.readiness
        guard let protected else { cancellation.set(true); return }
        let pendingIdentity = Atomic<PendingIdentity?>(value: nil)
        let cancellation = self.cancellation
        pendingObservation.set(combineLatest(visibility, locked, selected, FastSettings.recentChatsMenuChanged, archive, frozen).start(next: { visibility, locked, selected, enabled, archiveState, frozen in
            let identity = PendingIdentity(visibility: visibility, locked: locked, account: selected, enabled: enabled, archive: archiveState, frozen: frozen)
            let previous = pendingIdentity.swap(identity)
            let status = archiveState?.status(accountId)
            if previous.map({ $0 != identity }) == true || !compatible || locked || selected != accountId || !enabled || frozen || !permitsVisibility(visibility) || (status != .disabled && status != .unlocked) {
                cancellation.set(true)
            }
        }))
        let monitoredProtected = Signal<Set<PeerId>, NoError> { subscriber in
            let received = Atomic(value: false)
            return protected.start(next: { value in
                _ = received.swap(true)
                subscriber.putNext(value)
            }, completed: {
                if !received.with({ $0 }) { cancellation.set(true) }
                subscriber.putCompletion()
            })
        }
        observation.set(combineLatest(visibility, locked, selected, FastSettings.recentChatsMenuChanged, archive, frozen, monitoredProtected).start(next: { visibility, locked, selected, enabled, archiveState, frozen, protectedPeers in
            let identity = Identity(visibility: visibility, locked: locked, account: selected, enabled: enabled, archive: archiveState, frozen: frozen, protectedPeers: protectedPeers)
            let status = archiveState?.status(accountId)
            let allowed = compatible && !locked && selected == accountId && enabled && !frozen && permitsVisibility(visibility) && (status == .disabled || status == .unlocked)
            let current = state.modify { old in var next = old; next.update(identity: identity, allowed: allowed); return next }
            updates.set(current.revision)
            readiness.set(true)
        }))
    }

    deinit { observation.dispose(); pendingObservation.dispose() }

    public var changes: Signal<UInt64, NoError> { updates.get() }
    public var ready: Signal<Bool, NoError> { readiness.get() }
    public var cancelled: Signal<Bool, NoError> { cancellation.get() }

    public func capture(context: any AccountContextProtocol) -> RecentChatsAccess? {
        guard let epoch = state.with({ $0.token() }), let access = RecentChatsAccess.capture(context: context) else { return nil }
        return access.scoped(token: "\(id.uuidString)|\(epoch)", changes: changes, permits: { [self] in state.with { $0.permits(epoch) } }, permitsPeer: { [self] peerId in
            state.with { $0.permits(epoch, where: { !$0.protectedPeers.contains(peerId) }) }
        })
    }
}
