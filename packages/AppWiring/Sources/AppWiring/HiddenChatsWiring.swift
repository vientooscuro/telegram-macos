import ChatModeTypes
import LoomCore
import FeatureScreensUI
import TelegramContext
import Foundation
import PlatformServices
import HTMLBubbles
import GalleryUI
import TelegramMedia
import ChatListUI
import SwiftSignalKit
import Postbox
import TelegramCore
import HiddenChats
import LoomUI
import TelegramScreenBackend
import TelegramUtils
import InAppSettings
import InputDataUI

public final class HiddenChatsCoordinator {
    public static let shared = HiddenChatsCoordinator()

    private static let idleLimit: CFTimeInterval = 5 * 60

    private var transition: HiddenSpaceRevealTransition?
    private var workspaceObservations: [PlatformObservation] = []
    private let passcodeDisposable = MetaDisposable()
    private let hideDisposable = MetaDisposable()
    private let accountOwner = Atomic<HiddenAccountOwner?>(value: nil)
    private let accountOwnerValue = ValuePromise<HiddenAccountOwner?>(nil, ignoreRepeated: true)
    private var sharedAccounts: () -> SharedAccountCore? = { nil }
    private var idleTimer: Foundation.Timer?
    private var installed = false
    private var currentContext: () -> (any AppAccountContext)? = { nil }
    private var showEmptyPage: (Bool) -> Void = { _ in }
    private var closeWindows: (Set<PeerId>, AccountRecordId) -> Void = { _, _ in }

    private init() {}

    private static let emptyId = "widget.emptychat"
    public static func isEmptyPage(_ controller: LoomScreenHost) -> Bool { (controller as? LoomScreenController)?.screenId == emptyId }

    public static func emptyPage(_ context: any AppAccountContext, isPrivate: Bool) -> LoomScreenHost {
        return LoomScreens.controller(emptyId, context: context, state: ["hiddenSpace": .bool(isPrivate)]) as? LoomScreenHost ?? LoomScreenHost()
    }

    public static func replaceEmptyPage(_ previous: LoomScreenHost, with next: LoomScreenHost, in pages: LoomNavigationHost, context: any AppAccountContext) {
        context.cancelGlobalSearch.set(true)
        if pages.defaultEmpty === previous {
            pages.defaultEmpty = next
        }
        if pages.empty === previous {
            pages.empty = next
        }
        pages.gotoEmpty(false)
    }

    private func context(of account: AccountRecordId) -> (any AppAccountContext)? {
        return self.currentContext().flatMap { $0.account.id == account ? $0 : nil }
    }

    public func install(rootPath: String, accountManager: AccountManager<TelegramAccountManagerTypes>, isPasscodeLocked: Signal<Bool, NoError>, shared: @escaping () -> SharedAccountCore? = { nil }, context: @escaping () -> (any AppAccountContext)?,
                        showEmptyPage: @escaping (Bool) -> Void, closeWindows: @escaping (Set<PeerId>, AccountRecordId) -> Void = { _, _ in }) {
        guard !self.installed else {
            return
        }
        self.installed = true
        self.currentContext = context
        self.sharedAccounts = { shared() ?? (context()?.sharedContext as? SharedAccountCore) }
        self.showEmptyPage = showEmptyPage
        self.closeWindows = closeWindows
        HiddenChatsStorage.accountManager = accountManager
        HiddenChatsEntry.shared.configure(directory: URL(fileURLWithPath: rootPath).appendingPathComponent("hidden-space", isDirectory: true))
        HiddenChatsEntry.shared.enter = { [weak self] account, slot, origin in
            self?.enter(account: account, slot: slot, origin: origin)
        }
        ExcludedPeersHooks.excludedPeerIds = { [weak self] account in
            let hidden = HiddenChatsContext.context(for: account).visibility |> map { $0.hiddenPeerIds }
            guard let archive = self?.sharedAccounts()?.archiveLockSession else { return hidden }
            return combineLatest(hidden, archiveProtectedPeerIds(account: account, session: archive)) |> map { $0.union($1) } |> distinctUntilChanged
        }
        HiddenChatsEntry.shared.addChats = { [weak self] account in
            self?.context(of: account.id).map { self?.pickChatsToHide(context: $0) }
        }
        HiddenChatsEntry.shared.leave = { [weak self] account in
            self?.leave(context: HiddenChatsContext.context(for: account), animated: true)
        }
        HiddenChatsEntry.shared.hiddenAccounts = { [weak self] account in
            guard let self, self.currentContext()?.account === account, let accounts = self.sharedAccounts() else { return .single([]) }
            return self.accountOwnerValue.get() |> mapToSignal { owner in
                guard let owner, owner.accountId == account.id.int64 else { return .single([]) }
                return accounts.hiddenAccountManagementRows(owner: owner)
            }
        }
        HiddenChatsEntry.shared.changeHiddenAccount = { [weak self] account, id, hidden in
            guard let self, self.currentContext()?.account === account, let accounts = self.sharedAccounts(),
                  let owner = self.accountOwner.with({ $0 }), owner.accountId == account.id.int64 else { return }
            let permit = self.accountOwner
            _ = HiddenAccountsStore.update(accountManager: accounts.accountManager) { policy, accounts in
                guard permit.with({ $0 == owner }) else { return }
                policy.setHidden(hidden, accountId: id, owner: owner, activeAccountIds: accounts)
            }.start()
        }
        HiddenChatsEntry.shared.deleteCurrentSpace = { [weak self] account in
            let hidden = HiddenChatsContext.context(for: account)
            guard let self, let authorizationID = hidden.activeAccountAuthorizationID,
                  let store = HiddenChatsEntry.shared.spaceStore else {
                return
            }
            let owner = HiddenAccountOwner(accountId: account.id.int64, authorizationID: authorizationID)
            _ = (HiddenAccountsStore.release(owner: owner, accountManager: accountManager) |> deliverOnMainQueue).start(next: { keepingSlot in
                guard let keepingSlot, hidden.activeAccountAuthorizationID == authorizationID else { return }
                _ = hidden.deleteSpace(store: store, keepingSlot: keepingSlot).start()
                self.leave(context: hidden, animated: true)
            })
        }
        let events: [PlatformWorkspaceEvent] = [.willSleep, .screensDidSleep, .sessionDidResignActive, .screenDidLock]
        self.workspaceObservations = events.map { Platform.current.workspace.observe($0) { [weak self] in self?.lockAndLeave() } }
        self.passcodeDisposable.set((isPasscodeLocked |> deliverOnMainQueue).start(next: { [weak self] locked in
            if locked { self?.lockAndLeave() }
        }))
    }

    private func authorizeAccounts(account: Account, slot: any HiddenChatsSpaceSlot) {
        let owner = slot.accountAuthorizationID.map { HiddenAccountOwner(accountId: account.id.int64, authorizationID: $0) }
        _ = accountOwner.swap(owner)
        accountOwnerValue.set(owner)
        if let owner { sharedAccounts()?.unlockHiddenAccounts(owner: owner) }
    }

    public func relockAccountSession(preserveArchiveBiometricPrompt: Bool = false) {
        _ = accountOwner.swap(nil)
        accountOwnerValue.set(nil)
        sharedAccounts()?.relockHiddenAccounts(preserveArchiveBiometricPrompt: preserveArchiveBiometricPrompt)
    }

    private func lockAndLeave() {
        relockAccountSession()
        leaveAll()
    }

    private func enter(account: Account, slot: any HiddenChatsSpaceSlot, origin: PlatformHost) {
        guard let context = self.context(of: account.id), let window = origin.hostWindow else {
            return
        }
        let hidden = HiddenChatsContext.context(for: account)
        if hidden.isPrivate {
            if hidden.activeSlotIndex != slot.index {
                self.closeWindows(hidden.current.hiddenPeerIds, account.id)
                closeHiddenOverlays(context: context, peerIds: hidden.current.hiddenPeerIds)
                LoomModals.closeAll(in: context.window)
                hidden.closeMainSessions(at: context.timestamp)
                hidden.enterPrivate(slot: slot)
                self.showEmptyPage(true)
            }
            authorizeAccounts(account: account, slot: slot)
            context.cancelGlobalSearch.set(true)
            return
        }
        let transition = HiddenSpaceRevealTransition(context: context, window: window, origin: origin)
        hidden.closeMainSessions(at: context.timestamp)
        self.closeWindows(hidden.current.hiddenPeerIds, account.id)
        self.pauseLogging()
        hidden.enterPrivate(slot: slot)
        authorizeAccounts(account: account, slot: slot)
        self.showEmptyPage(true)
        self.startIdleTimer()
        self.reveal(transition)
    }

    private func reveal(_ transition: HiddenSpaceRevealTransition?) {
        self.transition = transition
        DispatchQueue.main.async(execute: { [weak self] in
            guard let transition, self?.transition === transition else {
                return
            }
            transition.reveal(completion: { [weak self] in
                if self?.transition === transition { self?.transition = nil }
            })
        })
    }

    private func pickChatsToHide(context: any AppAccountContext) {
        let hidden = HiddenChatsContext.context(for: context.account)
        let excluded = Array(hidden.current.hiddenPeerIds) + [context.peerId]
        let signal = LoomPeerPicker.present(window: context.window, context: context, title: L.hiddenChats.hideChats, source: .chats(settings: [.contacts, .remote, .groups, .channels, .bots], excludePeerIds: excluded), limit: 100)
        |> mapToSignal { peerIds -> Signal<Never, NoError> in
            scrubHiddenChatTraces(context: context, peerIds: Set(peerIds))
            return hidden.hide(peerIds) |> then(unpinHiddenChats(context: context, peerIds: Set(peerIds)))
        }
        self.hideDisposable.set(signal.start())
    }

    public func reconcilePins(context: any AppAccountContext) {
        let hidden = HiddenChatsContext.context(for: context.account)
        _ = (hidden.currentWhenLoaded |> take(1) |> mapToSignal { visibility -> Signal<Never, NoError> in
            if visibility.isPrivate { return .complete() }
            DeliveredNotifications.clear(peerIds: visibility.hiddenPeerIds, accountId: hidden.accountId)
            scrubHiddenChatTraces(context: context, peerIds: visibility.hiddenPeerIds)
            return unpinHiddenChats(context: context, peerIds: visibility.hiddenPeerIds)
        }).start()
    }

    private var pausedLogging: (file: Bool, console: Bool)?

    private func pauseLogging() {
        guard self.pausedLogging == nil else {
            return
        }
        self.pausedLogging = (file: Logger.shared.logToFile, console: Logger.shared.logToConsole)
        Logger.shared.logToFile = false
        Logger.shared.logToConsole = false
    }

    private func resumeLogging() {
        guard let paused = self.pausedLogging else {
            return
        }
        self.pausedLogging = nil
        Logger.shared.logToFile = paused.file
        Logger.shared.logToConsole = paused.console
    }

    private func closeHiddenOverlays(context: any AppAccountContext, peerIds: Set<PeerId>) {
        closeGalleryViewer(false)
        closePipVideo()
        Platform.current.filePreviews?.hide()
        if let player = APController.shared(context), let song = player.getAudioPlayer()?.currentSong, case let .song(message) = song.entry, peerIds.contains(message.id.peerId) {
            player.endInlinePlayer(animated: false)
        }
        context.mainShell?.closeForum()
    }

    private func leave(context hidden: HiddenChatsContext, animated: Bool = false) {
        guard hidden.isPrivate else {
            return
        }
        if accountOwner.with({ $0?.accountId == hidden.accountId.int64 }) {
            _ = accountOwner.swap(nil)
            accountOwnerValue.set(nil)
        }
        self.transition?.cancel()
        var leaveTransition: HiddenSpaceRevealTransition?
        if animated, let context = self.context(of: hidden.accountId) {
            let searchView = context.mainShell?.searchField
            let origin: PlatformHost? = searchView?.hostWindow === context.window ? searchView : (context.hostWindow.contentHost ?? searchView)
            leaveTransition = origin.flatMap { HiddenSpaceRevealTransition(context: context, window: context.window, origin: $0) }
        }
        let hiddenPeerIds = hidden.current.hiddenPeerIds
        hidden.leavePrivate()
        DeliveredNotifications.clear(peerIds: hiddenPeerIds, accountId: hidden.accountId)
        self.closeWindows(hiddenPeerIds, hidden.accountId)
        if let context = self.context(of: hidden.accountId) {
            scrubHiddenChatTraces(context: context, peerIds: hiddenPeerIds)
            closeHiddenOverlays(context: context, peerIds: hiddenPeerIds)
            LoomModals.closeAll(in: context.window)
            self.showEmptyPage(false)
        }
        self.reveal(leaveTransition)
        if !HiddenChatsContext.all().contains(where: { $0.isPrivate }) {
            self.stopIdleTimer()
            self.resumeLogging()
        }
    }

    public func leaveAll(animated: Bool = false) {
        for hidden in HiddenChatsContext.all() where hidden.isPrivate {
            self.leave(context: hidden, animated: animated)
        }
    }

    private func startIdleTimer() {
        self.idleTimer?.invalidate()
        let timer = PlatformTimer.runLoop(after: 30, repeats: true, block: { [weak self] _ in
            let input = Platform.current.input
            if min(input.idleTime, input.interactionIdleTime) >= HiddenChatsCoordinator.idleLimit {
                self?.lockAndLeave()
            }
        })
        RunLoop.main.add(timer, forMode: .common)
        self.idleTimer = timer
    }

    private func stopIdleTimer() {
        self.idleTimer?.invalidate()
        self.idleTimer = nil
    }
}

private func unpinHiddenChats(context: any AppAccountContext, peerIds: Set<PeerId>) -> Signal<Never, NoError> {
    if peerIds.isEmpty {
        return .complete()
    }
    let engine = context.engine
    let groups = context.account.postbox.transaction { transaction -> [(TogglePeerChatPinnedLocation, PeerId)] in
        var result: [(TogglePeerChatPinnedLocation, PeerId)] = []
        for groupId in [PeerGroupId.root, Namespaces.PeerGroup.archive] {
            for item in transaction.getPinnedItemIds(groupId: groupId) {
                if case let .peer(peerId) = item, peerIds.contains(peerId) {
                    result.append((.group(groupId), peerId))
                }
            }
        }
        return result
    }
    let folders = chatListFilterPreferences(engine: engine) |> take(1) |> map { preferences -> [(TogglePeerChatPinnedLocation, PeerId)] in
        var result: [(TogglePeerChatPinnedLocation, PeerId)] = []
        for filter in preferences.list {
            if case let .filter(id, _, _, data) = filter {
                for peerId in data.includePeers.pinnedPeers where peerIds.contains(peerId) {
                    result.append((.filter(id), peerId))
                }
            }
        }
        return result
    }
    return combineLatest(groups, folders) |> mapToSignal { groups, folders -> Signal<Never, NoError> in
        var signal: Signal<Never, NoError> = .complete()
        for (location, peerId) in groups + folders {
            signal = signal |> then(engine.peers.toggleItemPinned(location: location, itemId: .peer(peerId)) |> ignoreValues)
        }
        return signal
    }
}

private func scrubHiddenChatTraces(context: any AppAccountContext, peerIds: Set<PeerId>) {
    if peerIds.isEmpty {
        return
    }
    for peerId in peerIds {
        HTMLWidgetStorage.shared.removeAll(basePath: context.account.basePath, peerId: peerId)
    }
    let defaults = UserDefaults.settings
    var exact: Set<String> = []
    var prefixes: [String] = []
    var suffixed: [(prefix: String, suffix: String)] = []
    for peerId in peerIds {
        let described = "\(peerId)"
        let numeric = String(peerId.toInt64())
        exact.insert("\(described)_m_muted")
        exact.insert("\(described)_monoforum_state")
        exact.insert("promo_\(described)_1")
        exact.insert("pendingRequests2_\(described)")
        exact.insert("qrStudioLook_\(numeric)")
        prefixes.append("\(described)_confirm_paid_")
        prefixes.append("\(described)_kConfirmWebApp")
        prefixes.append("_biometric_bot_\(numeric)_")
        suffixed.append((prefix: "wk2_bot_access_", suffix: "_\(numeric)"))
        suffixed.append((prefix: "qrStudioLook_", suffix: "_\(numeric)"))
    }
    for key in defaults.dictionaryRepresentation().keys {
        if exact.contains(key) || prefixes.contains(where: { key.hasPrefix($0) }) || suffixed.contains(where: { key.hasPrefix($0.prefix) && key.hasSuffix($0.suffix) }) {
            defaults.removeObject(forKey: key)
        }
    }
}

public extension AppHooks {
    static var archiveBiometricsAvailable: () -> Bool = { false }
    static var verifyArchiveOwner: ((@escaping (Bool) -> Void) -> Void)?
}

func installArchiveLockAppActions() {
    func showPassword(context: any AccountContextProtocol, mode: ArchiveLockPasswordMode, completed: (() -> Void)? = nil) {
        guard context.isCurrent, !context.isExternal else { return }
        LoomScreens.open("settings.archive.lock", context: context, state: ["mode": .string(mode.rawValue)], native: ["mode": mode], presentation: .modal) { result in
            if result.isTruthy, context.isCurrent { completed?() }
        }
    }

    func unlock(context: any AccountContextProtocol, archive: ArchiveLockSession, completed: (() -> Void)? = nil) {
        let accountId = context.account.id
        guard let credential = archive.state.credential(accountId), credential.usesBiometrics,
              let verify = AppHooks.verifyArchiveOwner, AppHooks.archiveBiometricsAvailable() else {
            showPassword(context: context, mode: .unlock, completed: completed)
            return
        }
        guard context.isCurrent, !context.isExternal, !context.sharedContext.lockState.isLocked,
              let generation = archive.beginBiometricAttempt(accountId: accountId) else { return }
        verify { [weak context] success in
            guard archive.finishBiometricAttempt(generation: generation), let context, context.isCurrent, !context.sharedContext.lockState.isLocked else { return }
            if success, archive.authorize(accountId: accountId, credential: credential, generation: generation) {
                AppActions.perform(.archiveLockDidUnlock, context, HiddenAccountOwner(accountId: accountId.int64, authorizationID: credential.authorizationID))
                completed?()
            } else {
                showPassword(context: context, mode: .unlock, completed: completed)
            }
        }
    }

    AppActions.register(.archiveLockSession) { context, _ in
        (context.sharedContext as? SharedAccountCore)?.archiveLockSession ?? ArchiveLockSession(accountManager: context.sharedContext.accountManager)
    }
    AppActions.register(.archiveLockBiometricsAvailable) { _, _ in AppHooks.archiveBiometricsAvailable() }
    AppActions.register(.archiveLockShowPassword) { context, mode in
        guard let shared = context.sharedContext as? SharedAccountCore else { return }
        if mode == .unlock {
            unlock(context: context, archive: shared.archiveLockSession)
        } else {
            showPassword(context: context, mode: mode)
        }
    }
    AppActions.register(.archiveLockOpen) { context, present in
        guard let shared = context.sharedContext as? SharedAccountCore else { return }
        switch shared.archiveLockSession.state.status(context.account.id) {
        case .disabled, .unlocked:
            present()
        case .locked:
            unlock(context: context, archive: shared.archiveLockSession) {
                if shared.archiveLockSession.state.status(context.account.id) == .unlocked {
                    present()
                }
            }
        case .unavailable:
            break
        }
    }
    AppActions.register(.archiveLockDidUnlock) { context, owner in
        guard let shared = context.sharedContext as? SharedAccountCore, context.isCurrent, owner.accountId == context.account.id.int64 else { return }
        let state = shared.archiveLockSession.state
        guard state.status(context.account.id) == .unlocked, state.credential(context.account.id)?.authorizationID == owner.authorizationID else { return }
        shared.unlockHiddenAccounts(owner: owner)
    }
    AppActions.register(.archiveLockNow) { context, _ in
        (context.sharedContext as? SharedAccountCore)?.relockHiddenAccounts()
    }
    AppActions.register(.archiveLockHiddenAccounts) { context, _ in
        guard let shared = context.sharedContext as? SharedAccountCore else { return .single([]) }
        return shared.archiveLockSession.changes |> mapToSignal { state -> Signal<[(id: Int64, title: String, hidden: Bool)], NoError> in
            guard context.isCurrent, state.status(context.account.id) == .unlocked,
                  let credential = state.credential(context.account.id) else { return .single([]) }
            let owner = HiddenAccountOwner(accountId: context.account.id.int64, authorizationID: credential.authorizationID)
            return shared.hiddenAccountManagementRows(owner: owner)
            |> map { rows in rows.map { ($0.id, $0.title, $0.isHidden) } }
        }
    }
    AppActions.register(.archiveLockSetAccountHidden) { context, input in
        guard let shared = context.sharedContext as? SharedAccountCore, context.isCurrent else { return }
        let archive = shared.archiveLockSession
        let accountId = context.account.id
        let state = archive.state
        guard state.status(accountId) == .unlocked, let credential = state.credential(accountId) else { return }
        let owner = HiddenAccountOwner(accountId: accountId.int64, authorizationID: credential.authorizationID)
        _ = HiddenAccountsStore.update(accountManager: context.sharedContext.accountManager) { policy, accounts in
            guard archive.state.generation == state.generation else { return }
            policy.setHidden(input.1, accountId: input.0, owner: owner, activeAccountIds: accounts)
        }.start()
    }
    AppActions.register(.archiveLockProtectedPeers) { context, _ in
        guard let shared = context.sharedContext as? SharedAccountCore else { return .single([]) }
        return archiveProtectedPeerIds(account: context.account, session: shared.archiveLockSession)
    }
    AppActions.register(.archiveLockOpenGuardedPeer) { context, input in
        guard let shared = context.sharedContext as? SharedAccountCore, input.1() else { return }
        let archive = shared.archiveLockSession
        _ = (context.account.postbox.transaction { transaction in
            transaction.getPeerChatListIndex(input.0)?.0 == Namespaces.PeerGroup.archive
        } |> deliverOnMainQueue).startStandalone(next: { archived in
            guard input.1(), ScopedArchivePeerPolicy.allowsRecent(status: archive.state.status(context.account.id), archived: archived) else { return }
            input.2()
        })
    }
    AppActions.register(.archiveLockOpenBookmarkPeer) { context, input in
        guard let shared = context.sharedContext as? SharedAccountCore, input.2() else { return }
        let archive = shared.archiveLockSession
        let state = archive.state
        guard ScopedArchivePeerPolicy.allowsBookmark(status: state.status(context.account.id), expectedGeneration: input.1, currentGeneration: state.generation), input.2() else { return }
        input.3()
    }
    AppActions.register(.archiveLockOpenPeer) { context, input in
        guard let shared = context.sharedContext as? SharedAccountCore else { return }
        let archive = shared.archiveLockSession
        if archive.state.status(context.account.id) == .disabled {
            input.1()
            return
        }
        _ = (context.account.postbox.transaction { transaction in
            transaction.getPeerChatListIndex(input.0)?.0 == Namespaces.PeerGroup.archive
        } |> deliverOnMainQueue).startStandalone(next: { archived in
            if archived {
                guard !context.isExternal else { return }
                AppActions.perform(.archiveLockOpen, context, input.1)
            } else {
                input.1()
            }
        })
    }
    AppActions.register(.recentChatsAppUnlocked) { context, _ in !context.sharedContext.lockState.isLocked }
    AppActions.register(.recentChatsAppLockChanges) { context, _ in context.sharedContext.lockStates |> map { $0.isLocked } |> distinctUntilChanged }
    AppActions.register(.openRecentChat) { context, input in
        let (location, access) = input
        guard let shared = context.sharedContext as? SharedAccountCore, access.isValid(context: context) else { return }
        let peerId = PeerId(location.peerId)
        let account = context.account
        let recent = account.postbox.transaction { transaction -> Peer? in
            guard access.isValidSession(), access.allows(peerId: peerId), peerId.namespace != Namespaces.Peer.SecretChat,
                  shared.archiveLockSession.state.status(account.id) == .disabled || transaction.getPeerChatListIndex(peerId)?.0 != Namespaces.PeerGroup.archive,
                  location.threadId.map({ transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: $0) != nil }) ?? true else { return nil }
            return transaction.getPeer(peerId)
        }
        _ = (recent |> deliverOnMainQueue).startStandalone(next: { [weak context] peer in
            guard let context, let peer else { return }
            let canNavigate: () -> Bool = { [weak context] in
                guard let context, access.isValid(context: context), access.allows(peerId: peerId),
                      let visibility = HiddenChatsContext.context(for: account).currentIfLoaded,
                      !visibility.isPrivate, visibility.isVisible(peerId) else { return false }
                return true
            }
            guard canNavigate() else { return }
            let validity = access.changes(context: context, peerId: peerId)
            if let threadId = location.threadId {
                withGuardedArchivePeerAccess(context: context, peerId: peerId, canNavigate: canNavigate) {
                    guard canNavigate() else { return }
                    _ = (ForumUI.openTopic(threadId, peerId: peerId, context: context, animated: true, canNavigate: canNavigate, navigationValidity: validity) |> take(1)).startStandalone()
                }
            } else if peerIsChannelForum(peer) {
                withGuardedArchivePeerAccess(context: context, peerId: peerId, canNavigate: canNavigate) {
                    guard canNavigate() else { return }
                    ForumUI.open(peerId, addition: false, context: context, threadId: nil, canNavigate: canNavigate, navigationValidity: validity)
                }
            } else {
                context.openChat(.peer(peerId), canNavigate: canNavigate, navigationValidity: validity)
            }
        })
    }
}
