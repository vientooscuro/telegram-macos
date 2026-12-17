import Cocoa
import SwiftSignalKit
import Postbox
import TelegramCore
import BuildConfig
import TGUIKit
import LoomUI
import ObjcUtils
import InAppSettings
import NotificationsCore
import PasscodeCore
import WalletContext
import LocalAgent
import GalleryUI
import InstantPageUI
import PasscodeUI
import TelegramUtils

struct LockNotificationsData : Equatable {
    let screenLock:Bool
    let passcodeLock:Bool
    
    init() {
        self.screenLock = false
        self.passcodeLock = false
    }
    
    init(screenLock: Bool, passcodeLock: Bool) {
        self.screenLock = screenLock
        self.passcodeLock = passcodeLock
    }
    
    func withUpdatedScreenLock(_ lock: Bool) -> LockNotificationsData {
        return LockNotificationsData(screenLock: lock, passcodeLock: passcodeLock)
    }
    func withUpdatedPasscodeLock(_ lock: Bool) -> LockNotificationsData {
        return LockNotificationsData(screenLock: screenLock, passcodeLock: lock)
    }
    
    var isLocked: Bool {
        return screenLock || passcodeLock
    }
}

final class SharedNotificationBindings {
    let navigateToChat:(Account, PeerId) -> Void
    let navigateToThread:(Account, MessageId, MessageId?, MessageHistoryThreadData?) -> Void // threadId, fromId
    let navigateToStory:(Account, PeerId) -> Void
    let applyMaxReadIndexInteractively:(MessageIndex)->Void
    init(navigateToChat: @escaping(Account, PeerId) -> Void, navigateToThread: @escaping(Account, MessageId, MessageId?, MessageHistoryThreadData?) -> Void, navigateToStory: @escaping(Account, PeerId) -> Void, applyMaxReadIndexInteractively:@escaping(MessageIndex)->Void) {
        self.navigateToChat = navigateToChat
        self.navigateToThread = navigateToThread
        self.navigateToStory = navigateToStory
        self.applyMaxReadIndexInteractively = applyMaxReadIndexInteractively
    }
}


final class SharedNotificationManager : NSObject, NSUserNotificationCenterDelegate {
    static let applicationWindowsChanged = Notification.Name("Telegram.InstantPasscodeWindowsChanged")

    private let screenLocked: Promise<LockNotificationsData>
    private(set) var _lockedValue:LockNotificationsData = LockNotificationsData() {
        didSet {
            didUpdateLocked?(_lockedValue)
        }
    }
    
    var didUpdateLocked:((LockNotificationsData)->Void)? = nil
    
    private let passlockTrigger = PasscodeLockTrigger()
    private let passcodeLockDeferral = PasscodeLockDeferral()
    private let instantPasscodeWindowGate = InstantPasscodeWindowGate()
    private var hasPasscodeState = false
    private var passcodeEnabled: Bool?
    private var appliedAgentAccess: LocalAgentAccessLock?
    private let passcodeEnabledDisposable = MetaDisposable()
    private var agentLockPolicyObserver: NSObjectProtocol?

    var passlocked: Signal<Bool, NoError> {
        return passlockTrigger.signal
    }

    
    private func updateLocked(_ f:(LockNotificationsData) -> LockNotificationsData) {
        let value = f(_lockedValue)
        if value.isLocked && !_lockedValue.isLocked {
            MediaBoxPlaintextLeaseStore.shared.purgeAll()
        }
        applyAgentAccess(agentAccess(for: value))
        LocalMessageRestoreAccessGate.withAccessMutation {
            _lockedValue = value
        }
        if #available(macOS 10.15, *) {
            PasscodeSession.setApplicationAvailable(!_lockedValue.passcodeLock)
        }
        screenLocked.set(.single(_lockedValue))
        passcodeLockDeferral.updateLocked(_lockedValue.passcodeLock)
        if !_lockedValue.passcodeLock {
            instantPasscodeWindowGate.unlocked()
        }
    }

    private func agentAccess(for value: LockNotificationsData) -> LocalAgentAccessLock {
        return LocalAgentLockPolicy.access(passcodeEnabled: hasPasscodeState ? passcodeEnabled : nil, screenLocked: value.screenLock, passcodeLocked: value.passcodeLock, locksWithScreen: LocalAgentLockPolicy.locksWithScreen)
    }

    private func applyAgentAccess(_ access: LocalAgentAccessLock) {
        let previous = appliedAgentAccess
        appliedAgentAccess = access
        switch access {
        case .pending:
            LocalAgentPasscodeGate.shared.setLocked(true)
        case .locked:
            LocalAgentPasscodeGate.shared.setLocked(true)
            AIAssistantHistory.flushAll()
            AIAssistantEncryptedStorage.setLocked(true)
        case .open:
            if previous != .open || AIAssistantEncryptedStorage.isLocked {
                AIAssistantEncryptedStorage.setLocked(false)
                AIAssistantHistory.flushAll()
            }
            LocalAgentPasscodeGate.shared.setLocked(false)
        }
    }

    private func updateAgentAccess() {
        let access = agentAccess(for: _lockedValue)
        if access != appliedAgentAccess {
            applyAgentAccess(access)
        }
    }

    func deferUntilPasscodeUnlock(_ action: @escaping () -> Void) -> Bool {
        return passcodeLockDeferral.deferWhileLocked(action)
    }

    func presentWindowAfterPasscodeUnlock(_ action: @escaping () -> Void) {
        instantPasscodeWindowGate.perform(locked: _lockedValue.passcodeLock) { [weak self] in
            guard let self else { return }
            if self._lockedValue.passcodeLock {
                self.presentWindowAfterPasscodeUnlock(action)
            } else {
                action()
            }
        }
    }

    var isPasscodeLocked: Signal<Bool, NoError> {
        return screenLocked.get() |> map { $0.passcodeLock } |> distinctUntilChanged
    }
    
    private let notificationListener: NotificationListener
    private let inAppSettingsDisposable = MetaDisposable()
    private let accountPrivacyDisposable = MetaDisposable()
    private let archivePrivacyDisposables = DisposableDict<AccountRecordId>()
    private let lockTimeoutDisposable = MetaDisposable()
    private let instantPasscodeVisibilityDisposable = MetaDisposable()
    private var instantPasscodeActivationObserver: NSObjectProtocol?
    let accountManager: AccountManager<TelegramAccountManagerTypes>
    
    var activeAccounts: (primary: Account?, accounts: [(AccountRecordId, Account)]) {
        return notificationListener.activeAccounts
    }
    let bindings: SharedNotificationBindings
    let canNotify: (AccountRecordId) -> Bool
    private let archiveLock: ArchiveLockSession
    
    private var lockers:[ModalViewController] = []
    private var localWipeOutcome: Signal<Bool, NoError>?
    
    init(activeAccounts: Signal<(primary: Account?, accounts: [(AccountRecordId, Account)]), NoError>, accountManager: AccountManager<TelegramAccountManagerTypes>, bindings: SharedNotificationBindings, archiveLock: ArchiveLockSession, canNotify: @escaping (AccountRecordId) -> Bool) {
        let screenLocked = Promise(LockNotificationsData())
        self.screenLocked = screenLocked
        self.notificationListener = NotificationListener(accountManager: accountManager, screenLocked: screenLocked.get() |> map { $0.isLocked }, archiveLock: archiveLock, canNotify: canNotify)
        self.accountManager = accountManager
        self.bindings = bindings
        self.canNotify = canNotify
        self.archiveLock = archiveLock
        
        
        super.init()

        if #available(macOS 10.15, *) {
            PasscodeSession.setApplicationAvailable(true)
        }
        
        UNUserNotifications.initialize(manager: self)
        accountPrivacyDisposable.set((HiddenAccountsStore.policy(accountManager: accountManager)
        |> map { $0.map { Set($0.owners.keys) } ?? [] }
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { hiddenIds in
            UNUserNotifications.current?.clearNotifies(hiddenAccountIds: hiddenIds)
        }))
        
        inAppSettingsDisposable.set((appNotificationSettings(accountManager: accountManager) |> deliverOnMainQueue).start(next: { [weak self] inAppSettings in
            self?.notificationListener.showNotificationsOutOfFocus = inAppSettings.showNotificationsOutOfFocus
            self?.requestUserAttention = inAppSettings.requestUserAttention
        }))

        UNUserNotifications.current?.authorize(completion: { value in
            
        })
        
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenIsLocked), name: NSNotification.Name(rawValue: "com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenIsUnlocked), name: NSNotification.Name(rawValue: "com.apple.screenIsUnlocked"), object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenIsLocked), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sessionDidBecomeActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        if LocalAgentScreenLock.isCurrentSessionLocked {
            updateLocked { $0.withUpdatedScreenLock(true) }
            _isLockedValue.set(true)
        }

        passcodeEnabledDisposable.set((accountManager.accessChallengeData() |> map { $0.data.isLockable } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { [weak self] enabled in
            self?.passcodeEnabled = enabled
            self?.updateAgentAccess()
        }))
        var instantVisibility = InstantPasscodeVisibility()
        if NSApp.isActive { instantVisibility.becameActive() }
        instantPasscodeActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                instantVisibility.becameActive()
                return
            }
            let systemUI = InstantPasscodeVisibility.isSystemUI(bundleIdentifier: app.bundleIdentifier)
            guard instantVisibility.activatedOther(isInteractive: app.activationPolicy != .prohibited, isSystemUI: systemUI, enabled: FastSettings.instantPasscodeLock) else { return }
            self?.requestInstantPasscodeLock()
        }
        instantPasscodeVisibilityDisposable.set((Self.instantApplicationVisibility() |> deliverOnMainQueue).start(next: { [weak self] visible in
            guard instantVisibility.update(visible: visible, enabled: FastSettings.instantPasscodeLock) else { return }
            self?.requestInstantPasscodeLock()
        }))
        agentLockPolicyObserver = NotificationCenter.default.addObserver(forName: LocalAgentLockPolicy.didChange, object: nil, queue: .main, using: { [weak self] _ in
            self?.updateAgentAccess()
        })

        
        _ = (passlockTrigger.signal |> mapToSignal { show in additionalSettings(accountManager: accountManager) |> take(1) |> map { (show, $0) }} |> deliverOnMainQueue |> mapToSignal { show, settings -> Signal<Bool, NoError> in
            if show {
                LocalAgentPasscodeGate.shared.setLocked(true)
                closeInstantView()
                closeGalleryViewer(false)
                closePipVideo()
                
                var signals:[Signal<Bool, NoError>] = []

                let lock: (AccountContext)->Void = { context in
                    closeAllModals(window: context.window)
                    context.sharedContext.closeCallWindowModals()
                    _ = context.sharedContext.getAudioPlayer()?.pause()
                    let unlocked = ValuePromise<Bool>(false)
                    guard let controller = PasscodeLockController(accountManager, useTouchId: settings.useTouchId, logoutImpl: {
                        return self.logout()
                    }, onUnlock: {
                        unlocked.set(true)
                    }) else {
                        Logger.shared.log("PasscodeLock", "the lock screen could not be loaded")
                        signals.append(.single(false))
                        return
                    }

                    self.lockers.append(controller)
                    showModal(with: controller, for: context.window, isOverlay: true)
                    signals.append(unlocked.get())
                }
                appDelegate?.enumerateExternalChatContexts(lock)
                appDelegate?.enumerateAccountContexts(lock)
                let signal: Signal<Bool, NoError> = combineLatest(signals)
                |> map { values in
                    return passcodeLockIsActive(unlockedByWindow: values, loggedOut: false)
                }
                return .single(show && !signals.isEmpty) |> then(signal)
            }
            if !self.hasPasscodeState {
                return .single(false)
            }
            return .never()
        } |> deliverOnMainQueue).start(next: { lock in
                
                appDelegate?.enumerateAccountContexts({ context in
                    setRootSplitHidden(lock, in: context.window)
                })
                if !lock {
                    while !self.lockers.isEmpty {
                        self.lockers.removeLast().close()
                    }
                }
                
                self.hasPasscodeState = true
                self.updateLocked { previous -> LockNotificationsData in
                    return previous.withUpdatedPasscodeLock(lock)
                }
                self.instantPasscodeWindowGate.published(locked: lock)
            })
        
        _ = (activeAccounts |> deliverOnMainQueue).start(next: { accounts in
            let activeIds = Set(accounts.accounts.map { $0.0 })
            for (id, _) in self.activeAccounts.accounts where !activeIds.contains(id) {
                self.archivePrivacyDisposables.set(nil, forKey: id)
            }
            for (id, account) in accounts.accounts {
                self.archivePrivacyDisposables.set((archiveProtectedPeerIds(account: account, session: self.archiveLock) |> deliverOnMainQueue).start(next: { peers in
                    UNUserNotifications.current?.clearNotifies(peerIds: peers, accountId: id)
                }), forKey: id)
            }
            self.notificationListener.updateAccounts(accounts)
        })
        
        
        let cachedLockTimeout = Atomic<Int32??>(value: nil)
        lockTimeoutDisposable.set(combineLatest(accountManager.accessChallengeData(), passcodeSettingsView(accountManager)).start(next: { challenge, settings in
            let _ = cachedLockTimeout.swap(.some(challenge.data.isLockable ? settings.timeout : nil))
        }))
        
        let idleTicks = Signal<Void, NoError>.single(Void()) |> delay(10, queue: Queue.concurrentDefaultQueue()) |> restart
        passlockTrigger.installIdleTrigger(self.passlockCheck(idleTicks, cachedLockTimeout: cachedLockTimeout))
        passlockTrigger.trigger(self.passlockCheck(.single(Void()), cachedLockTimeout: cachedLockTimeout))

    }

    deinit {
        instantPasscodeVisibilityDisposable.dispose()
        if let instantPasscodeActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(instantPasscodeActivationObserver)
        }
    }

    private func requestInstantPasscodeLock() {
        updatePasslock(accountManager.transaction { transaction in
            FastSettings.instantPasscodeLock && transaction.getAccessChallengeData().isLockable
        })
    }

    private static func instantApplicationVisibility() -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let center = NotificationCenter.default
            let update = {
                var windows: [NSWindow] = []
                appDelegate?.enumerateAccountContexts { windows.append($0.window) }
                appDelegate?.enumerateExternalChatContexts { windows.append($0.window) }
                subscriber.putNext(!NSApp.isHidden && windows.contains { $0.isVisible && !$0.isMiniaturized })
            }
            let names: [Notification.Name] = [NSApplication.didHideNotification, NSApplication.didUnhideNotification, NSApplication.didBecomeActiveNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification, applicationWindowsChanged]
            let tokens = names.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    if name == NSWindow.willCloseNotification {
                        DispatchQueue.main.async(execute: update)
                    } else {
                        update()
                    }
                }
            }
            DispatchQueue.main.async(execute: update)
            return ActionDisposable { tokens.forEach { center.removeObserver($0) } }
        } |> distinctUntilChanged
    }

    private func passlockCheck(_ ticks: Signal<Void, NoError>, cachedLockTimeout: Atomic<Int32??>) -> Signal<Bool, NoError> {
        let accountManager = self.accountManager
        return ticks |> mapToSignal { () -> Signal<Int32?, NoError> in
            if let timeout = cachedLockTimeout.with({ $0 }) {
                return .single(timeout)
            }
            return accountManager.transaction { transaction -> Int32? in
                if transaction.getAccessChallengeData().isLockable {
                    return passcodeSettings(transaction).timeout
                } else {
                    return nil
                }
            }
            } |> map { timeout -> Bool in
                if let timeout = timeout {
                    return Int64(timeout) < SystemIdleTime()
                } else  {
                    return false
                }
            }
            |> filter { [weak self] _ in
                return self?._lockedValue.passcodeLock == false
            }
            |> deliverOnMainQueue
    }
    
    func updatePasslock(_ signal: Signal<Bool, NoError>) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.updatePasslock(signal)
            }
            return
        }
        guard !_lockedValue.passcodeLock else {
            return
        }
        let request = instantPasscodeWindowGate.beginRequest()
        passlockTrigger.trigger(signal |> deliverOnMainQueue |> map { [weak self] accepted in
            if let self {
                self.instantPasscodeWindowGate.resolve(request, accepted: accepted, locked: self._lockedValue.passcodeLock)
            }
            return accepted
        })
    }
    
    func find(_ id: AccountRecordId?) -> AccountContext? {
        return appDelegate?.activeContext(for: id)
    }
    
    func logout() -> Signal<Bool, NoError> {
        if let localWipeOutcome = self.localWipeOutcome {
            return localWipeOutcome
        }
        guard let rootPath = appDelegate?.containerUrl else {
            return .single(false)
        }
        let accountManager = self.accountManager
        let outcome = Promise<Bool>()
        let result = outcome.get() |> take(1)
        self.localWipeOutcome = result
        let committed: Signal<Bool, NoError> = Signal { subscriber in
            let lock = acquireLocalWipeLock(rootPath: rootPath)
            guard writeLocalWipeMarker(rootPath: rootPath) else {
                releaseLocalWipeLock(lock)
                Logger.shared.log("LocalWipe", "marker could not be written, logout aborted")
                subscriber.putNext(false)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let shredded = shredLocalDatabaseKey(rootPath: rootPath)
            if #available(macOS 10.15, *) {
                _ = try? resetWalletLocalSecrets()
            }
            Logger.shared.log("LocalWipe", "marker written, key shredded: \(shredded)")
            subscriber.putNext(true)
            subscriber.putCompletion()
            return EmptyDisposable
        } |> runOn(Queue.concurrentDefaultQueue())
        let serverLogout = (accountManager.accountRecords() |> take(1) |> mapToSignal { view -> Signal<Never, NoError> in
            let ids = Set(view.records.map(\.id))
            let recordsRemoved = accountManager.accountRecords()
            |> filter { observed in !observed.records.contains(where: { ids.contains($0.id) }) }
            |> take(1)
            |> ignoreValues
            return combineLatest(ids.map { logoutFromAccount(id: $0, accountManager: accountManager, alreadyLoggedOutRemotely: false) })
            |> ignoreValues
            |> then(recordsRemoved)
        })
        |> timeout(5.0, queue: Queue.mainQueue(), alternate: .complete())
        _ = (committed |> deliverOnMainQueue).start(next: { [weak self] committed in
            guard committed else {
                self?.localWipeOutcome = nil
                outcome.set(.single(false))
                return
            }
            LocalAgentAccountLifecycle.accountsRemoved(nil)
            self?.passcodeLockDeferral.discardPendingAction()
            _ = (serverLogout |> deliverOnMainQueue).start(completed: {
                SharedNotificationManager.relaunchAfterLocalWipe()
            })
        })
        return result
    }

    static func relaunchAfterLocalWipe() {
        do {
            try appRelaunchProcess().run()
        } catch {
            Logger.shared.log("LocalWipe", "relaunch failed: \(error)")
        }
        NSApp.terminate(nil)
    }
    
    
    @objc func screenIsLocked() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.screenIsLocked() }
            return
        }
        
        if !_lockedValue.passcodeLock {
            updatePasslock(accountManager.transaction { transaction -> Bool in
                switch transaction.getAccessChallengeData() {
                case .none:
                    return false
                default:
                    return true
                }
            })
        }
        
        updateLocked { (previous) -> LockNotificationsData in
            return previous.withUpdatedScreenLock(true)
        }
        _isLockedValue.set(true)
        Queue.mainQueue().async { [weak self] in
            if self?._lockedValue.screenLock == true {
                appDelegate?.pauseForkMediaForBackground()
            }
        }
    }
    
    @objc func sessionDidBecomeActive() {
        LocalAgentScreenLock.whenUnlocked { [weak self] in
            guard let self, self._lockedValue.screenLock else {
                return
            }
            self.screenIsUnlocked()
        }
    }

    @objc func screenIsUnlocked() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.screenIsUnlocked() }
            return
        }
        updateLocked { (previous) -> LockNotificationsData in
            return previous.withUpdatedScreenLock(false)
        }
        _isLockedValue.set(false)
    }
    
    private let _isLockedValue = ValuePromise(false, ignoreRepeated: true)
    var isLockedValue: Signal<Bool, NoError> {
        return _isLockedValue.get()
    }

    
    var isLocked: Bool {
        return _lockedValue.isLocked
    }
    
    private(set) var requestUserAttention: Bool = false
}

func setRootSplitHidden(_ hidden: Bool, in window: NSWindow) {
    for subview in window.contentView?.subviews ?? [] {
        if let container = subview as? ApplicationContainerView {
            container.setSplitHidden(hidden)
            break
        }
        if let subview = subview as? LoomSplitView {
            subview.isHidden = hidden
            break
        }
    }
}
