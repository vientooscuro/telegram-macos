import HiddenChats
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore

final class BookmarkAccessScope {
    private struct Identity: Equatable {
        let visibility: HiddenChatsVisibility
        let locked: Bool
        let selectedAccount: AccountRecordId?
        let enabled: Bool
        let archiveState: ArchiveLockSession.State?
        let frozen: Bool
    }

    private let state = Atomic(value: BookmarkAccessEpoch<Identity>())
    private let observation = MetaDisposable()

    static func frozenStatus(context: any AccountContextProtocol) -> Signal<Bool, NoError> {
        let key = PreferencesKeys.appConfiguration
        return context.account.postbox.preferencesView(keys: [key])
        |> map { view in
            let configuration = view.values[key]?.get(AppConfiguration.self) ?? .defaultValue
            return configuration.getGeneralValue("freeze_since_date", orElse: 0) != 0
        }
        |> distinctUntilChanged
    }

    init(context: any AccountContextProtocol) {
        let hidden = HiddenChatsContext.context(for: context.account)
        let visibility = hidden.visibilityWhenLoaded
        let locked = context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged
        let selected = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
        let archive = AppActions.perform(.archiveLockSession, context)
        let changes: Signal<ArchiveLockSession.State?, NoError> = archive.map { $0.changes |> map(Optional.some) } ?? .single(nil)
        let state = self.state
        let frozen = Self.frozenStatus(context: context)
        observation.set(combineLatest(visibility, locked, selected, FastSettings.messageBookmarksChanged, changes, frozen).start(next: { visibility, locked, selected, enabled, archiveState, frozen in
            let status = archiveState?.status(context.account.id)
            let allowed = enabled && !locked && selected == context.account.id && !frozen && (status == .disabled || status == .unlocked)
            let identity = Identity(visibility: visibility, locked: locked, selectedAccount: selected, enabled: enabled, archiveState: archiveState, frozen: frozen)
            _ = state.modify { previous in
                var updated = previous
                updated.update(identity: identity, allowed: allowed)
                return updated
            }
        }))
    }

    deinit { observation.dispose() }
    func token() -> UInt64? { state.with { $0.token() } }
    func permits(_ token: UInt64) -> Bool { state.with { $0.permits(token) } }
}
