import Foundation
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore
#if !SHARE
import PlatformServices
#endif

open class SharedAccountCore {
    public let accountManager: AccountManager<TelegramAccountManagerTypes>
    public private(set) var openAccounts: OpenAccounts!
    public var activeAccounts: Signal<OpenAccounts.State, NoError> { openAccounts.states }

    public let archiveLockSession: ArchiveLockSession
    public var signedInAccounts: Signal<[Account], NoError> { openAccounts.signedInAccounts }
    public func canOpenAccount(_ id: AccountRecordId) -> Bool { openAccounts?.canOpen(id) == true }
    public func canExposeAccountOutsideApp(_ id: AccountRecordId) -> Bool { openAccounts?.canOpen(id, externally: true) == true }
    public var externallyVisibleAccounts: Signal<(primary: Account?, accounts: [(AccountRecordId, Account, Int32)]), NoError> {
        activeAccounts |> map { [weak self] snapshot in
            let accounts = snapshot.accounts.filter { self?.canExposeAccountOutsideApp($0.0) == true }
            return (accounts.first { $0.0 == snapshot.primary?.id }?.1 ?? accounts.first?.1, accounts)
        }
    }

    #if !SHARE
    public func unlockHiddenAccounts(owner: HiddenAccountOwner) { openAccounts.updateAccess { $0.unlock(owner: owner) } }
    public func relockHiddenAccounts(preserveArchiveBiometricPrompt: Bool = false) {
        archiveLockSession.relock(preserveBiometricPrompt: preserveArchiveBiometricPrompt)
        openAccounts?.updateAccess { $0.relock() }
    }
    #endif

    private let accountsWithInfo = Promise<(primary: AccountRecordId?, accounts: [AccountWithInfo])>()
    public var activeAccountsWithInfo: Signal<(primary: AccountRecordId?, accounts: [AccountWithInfo]), NoError> { accountsWithInfo.get() }

    private var launchActions: [AccountRecordId: LaunchNavigation] = [:]

    #if !SHARE
    private let settings = Atomic(value: BaseApplicationSettings.defaultSettings)
    private let settingsDisposable = MetaDisposable()
    private var batteryLevel = 100.0
    private var batteryObservation: PlatformObservation?
    private var powerObserver: NSObjectProtocol?
    private let enhancedPower = MetaDisposable()
    private var lowPower: Bool {
        #if os(macOS)
        if #available(macOS 12.0, *) { return ProcessInfo.processInfo.isLowPowerModeEnabled }
        #endif
        return false
    }

    public var baseSettings: BaseApplicationSettings { settings.with { $0 } }
    public var baseApplicationSettings: Signal<BaseApplicationSettings, NoError> { baseAppSettings(accountManager: accountManager) }

    public func isLite(_ key: LiteModeKey = .any) -> Bool { baseSettings.liteMode.isLite(key: key, batteryLevel: batteryLevel, systemLowPower: lowPower) }
    open func baseSettingsChanged() {}
    open func batteryChanged() {}
    #endif

    public init(accountManager: AccountManager<TelegramAccountManagerTypes>) {
        self.accountManager = accountManager
        archiveLockSession = ArchiveLockSession(accountManager: accountManager)
    }

    #if !SHARE
    deinit {
        settingsDisposable.dispose()
        enhancedPower.dispose()
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
    }

    public func observeSettings() {
        LiteMode.current = { [weak self] in (self?.baseSettings.liteMode ?? .standart, self?.batteryLevel ?? 100) }
        settingsDisposable.set((baseApplicationSettings |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self else { return }
            _ = settings.swap(value)
            baseSettingsChanged()
        }))
        #if os(macOS)
        if #available(macOS 12.0, *) {
            powerObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo, queue: .main) { [weak self] _ in
                self?.batteryChanged()
            }
        }
        #endif
        batteryObservation = Platform.current.power.observeBattery(on: .main) { [weak self] battery in
            self?.batteryLevel = Double(battery.percent ?? 100)
            self?.batteryChanged()
        }
    }
    #endif

    public func openAccounts(with host: OpenAccounts.Host) {
        openAccounts = OpenAccounts(accountManager, host: host, hidden: { [weak self] in self?.accountHidden($0) }, closed: { [weak self] in self?.accountClosed($0) })
        #if !SHARE
        enhancedPower.set(combineLatest(queue: .mainQueue(), signedInAccounts, baseApplicationSettings).start(next: { accounts, settings in
            let mode = settings.liteMode
            for account in accounts {
                _ = reconcileEnhancedPowerSaving(postbox: account.postbox, enabled: mode.enhancedPowerSaving, generation: mode.enhancedPowerSavingGeneration, revision: mode.enhancedPowerSavingRevision).start()
            }
        }))
        #endif
        accountsWithInfo.set(activeAccounts |> mapToSignal { primary, accounts, _ -> Signal<(primary: AccountRecordId?, accounts: [AccountWithInfo]), NoError> in
            combineLatest(accounts.map { _, account, _ -> Signal<AccountWithInfo?, NoError> in
                TelegramEngine(account: account).data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: account.peerId))
                    |> map { peer in peer.map { AccountWithInfo(account: account, peer: $0._asPeer()) } }
                    |> distinctUntilChanged
            }) |> map { (primary?.id, $0.compactMap { $0 }) }
        })
    }

    open func accountHidden(_ id: AccountRecordId) {}
    open func accountClosed(_ id: AccountRecordId) {}

    public func clearDatabaseMemoryCaches() {
        openAccounts.clearCaches()
        openAccounts.releaseMemory()
    }

    public func releaseDatabaseMemory(keepingPrimary: Bool = false) { openAccounts.releaseMemory(keepingPrimary: keepingPrimary) }

    public func beginNewAuth(testingEnvironment: Bool) { openAccounts.beginSignIn(testing: testingEnvironment) }

    public func getLaunchActionOnce(for accountId: AccountRecordId) -> LaunchNavigation? {
        assert(Queue.mainQueue().isCurrent())
        return launchActions.removeValue(forKey: accountId)
    }

    open func switchToAccount(id: AccountRecordId, action: LaunchNavigation?) {
        guard canOpenAccount(id), openAccounts.state?.primary?.id != id else { return }
        assert(Queue.mainQueue().isCurrent())
        if let action { launchActions[id] = action }
        #if SHARE
        openAccounts.show(id)
        #else
        openAccounts.select(id)
        #endif
    }
}
