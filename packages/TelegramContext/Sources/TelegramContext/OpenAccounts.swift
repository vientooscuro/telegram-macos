import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore

public final class OpenAccounts {
    public typealias State = (primary: Account?, accounts: [(AccountRecordId, Account, Int32)], currentAuth: UnauthorizedAccount?)
    public typealias SignInRequest = (account: UnauthorizedAccount, otherAccounts: [(String?, AccountRecordId, Bool)])

    public struct Host {
        let open: (AccountEntry) -> Signal<AccountResult, NoError>, openSignIn: (AccountEntry) -> Signal<AccountResult, NoError>
        let setup: (Account) -> Void, upgrading: (Float, Bool) -> Void
        let cleanup: () -> Signal<Void, NoError>, signsInToTest: Bool

        public init(open: @escaping (AccountEntry) -> Signal<AccountResult, NoError>, openSignIn: @escaping (AccountEntry) -> Signal<AccountResult, NoError>, setup: @escaping (Account) -> Void,
                    upgrading: @escaping (Float, Bool) -> Void = { _, _ in }, cleanup: @escaping () -> Signal<Void, NoError>, signsInToTest: Bool) {
            (self.open, self.openSignIn, self.setup, self.upgrading, self.cleanup, self.signsInToTest) = (open, openSignIn, setup, upgrading, cleanup, signsInToTest)
        }
    }

    enum Opened {
        case upgrading(Float), ready(AccountRecordId, Account?, Int32)
    }

    private struct Person: Hashable {
        let peerId: PeerId, isTesting: Bool
    }

    private var opened: State?
    private let access = Atomic(value: HiddenAccountsSessionState())
    private let all = Promise<[Account]>()
    public var hasSignedInAccounts: Bool { opened?.accounts.isEmpty == false }
    public var signedInAccounts: Signal<[Account], NoError> { all.get() }
    public private(set) var state: State?
    public var states: Signal<State, NoError> { published.get() }
    public var signIns: Signal<SignInRequest?, NoError> {
        states |> distinctUntilChanged(isEqual: { $0.currentAuth === $1.currentAuth && $0.accounts.map(\.0) == $1.accounts.map(\.0) }) |> mapToSignal { state -> Signal<SignInRequest?, NoError> in
            guard let account = state.currentAuth else { return .single(nil) }
            let others = state.accounts.map { id, opened, _ in
                opened.postbox.transaction { transaction in
                    ((transaction.getPeer(opened.peerId) as? TelegramUser)?.phone, id, opened.testingEnvironment)
                }
            }
            return combineLatest(others) |> map { (account, $0) }
        } |> deliverOnMainQueue
    }

    public let manager: AccountManager<TelegramAccountManagerTypes>
    private let host: Host, hidden: (AccountRecordId) -> Void, closed: (AccountRecordId) -> Void
    private let published = Promise<State>()
    private let records = MetaDisposable(), opening = MetaDisposable(), cleanup = MetaDisposable(), backups = DisposableDict<AccountRecordId>(), sessions = DisposableDict<AccountRecordId>()
    private var cleansUp = false

    public init(_ manager: AccountManager<TelegramAccountManagerTypes>, host: Host, hidden: @escaping (AccountRecordId) -> Void = { _ in }, closed: @escaping (AccountRecordId) -> Void) {
        (self.manager, self.host, self.hidden, self.closed) = (manager, host, hidden, closed)
    }

    deinit {
        for disposable in [records, opening, cleanup, backups, sessions] as [Disposable] { disposable.dispose() }
    }

    public func start() {
        let entries = manager.accountRecords() |> map(AccountEntries.init) |> distinctUntilChanged
        records.set(combineLatest(queue: .mainQueue(), entries, HiddenAccountsStore.policy(accountManager: manager)).start(next: { [weak self] entries, policy in
            guard let self else { return }
            self.updateAccess { $0.updatePolicy(policy) }
            #if !SHARE
            let ids = Set(entries.accounts.map { $0.id.int64 })
            if policy?.owners.contains(where: { !ids.contains($0.key) || !ids.contains($0.value.accountId) }) == true {
                _ = HiddenAccountsStore.update(accountManager: self.manager) { $0.removeInactive(accountIds: $1) }.start()
            }
            #endif
            self.open(entries)
        }))
    }

    public func beginSignIn(testing: Bool) {
        _ = manager.transaction { [host] transaction in
            guard canAddAccount(recordCount: activeAccountRecordCount(transaction.getRecords())) else { return }
            _ = transaction.createAuth([.environment(AccountEnvironmentAttribute(environment: testing || host.signsInToTest ? .test : .production))])
        }.start()
    }

    public func select(_ id: AccountRecordId) {
        guard canOpen(id) else { return }
        _ = manager.transaction { [access] transaction in
            var latest = access.with { $0 }
            latest.updatePolicy(HiddenAccountsStore.policy(transaction: transaction))
            if latest.canOpen(id.int64) { transaction.switchCurrent(to: id) }
        }.start()
    }

    public func show(_ id: AccountRecordId) {
        guard var state, canOpen(id), let account = state.accounts.first(where: { $0.0 == id }) else { return }
        state.primary = account.1
        self.state = state
        published.set(.single(state))
    }

    func clearCaches() { opened?.accounts.forEach { $0.1.postbox.clearCaches() } }

    public func releaseMemory(keepingPrimary: Bool = false) {
        if keepingPrimary && state == nil { return }
        for (_, account, _) in opened?.accounts ?? [] {
            if keepingPrimary && account === state?.primary {
                account.postbox.mediaBox.storageBox.releaseMemory()
                account.postbox.mediaBox.cacheStorageBox.releaseMemory()
            } else {
                account.postbox.releaseMemory()
            }
        }
        manager.releaseMemory()
    }

    func canOpen(_ id: AccountRecordId, externally: Bool = false) -> Bool {
        #if SHARE
        return access.with { $0.canOpen(id.int64, externally: true) }
        #else
        return access.with { $0.canOpen(id.int64, externally: externally) }
        #endif
    }

    func updateAccess(_ change: (inout HiddenAccountsSessionState) -> Void) {
        let previous = access.with { $0 }
        var next = previous
        change(&next)
        guard previous != next else { return }
        _ = access.swap(next)
        if let opened { publish(opened) }
    }

    private func publish(_ snapshot: State) {
        let visible = snapshot.accounts.filter { canOpen($0.0) }
        let preferred = access.with { $0.preferredAccountId(snapshot.accounts.map { $0.0.int64 }, preferred: snapshot.primary?.id.int64) }
        let primary = visible.first { $0.0.int64 == preferred }?.1 ?? visible.first?.1
        #if !SHARE
        for (_, account, _) in state?.accounts ?? [] where !visible.contains(where: { $0.1 === account }) {
            AccountPresence.keep(account, connected: false, online: false)
            if snapshot.accounts.contains(where: { $0.1 === account }) { hidden(account.id) }
        }
        #endif
        if let current = state?.primary, current !== primary { current.postbox.clearCaches() }
        let visibleState: State = (primary, visible, snapshot.currentAuth)
        state = visibleState
        published.set(.single(visibleState))
        #if !SHARE
        if let previous = snapshot.primary?.id, let primary, !canOpen(previous) {
            _ = manager.transaction { [access] transaction in
                guard transaction.getCurrent()?.0 == previous else { return }
                var latest = access.with { $0 }
                latest.updatePolicy(HiddenAccountsStore.policy(transaction: transaction))
                if !latest.canOpen(previous.int64), latest.canOpen(primary.id.int64) { transaction.switchCurrent(to: primary.id) }
            }.start()
        }
        #endif
    }

    private func open(_ entries: AccountEntries) {
        let state = opened
        let added = entries.accounts.filter { entry in state?.accounts.contains { $0.0 == entry.id } != true }.map { [host] entry in
            host.open(entry) |> map { result -> Opened in
                switch result {
                case let .authorized(account):
                    host.setup(account)
                    return .ready(entry.id, account, entry.order)
                case let .upgrading(progress): return .upgrading(progress)
                case .unauthorized: return .ready(entry.id, nil, entry.order)
                }
            }
        }
        var signIn: Signal<UnauthorizedAccount?, NoError> = .single(nil)
        if let auth = entries.auth, auth.id != state?.currentAuth?.id {
            signIn = host.openSignIn(auth) |> map { result in
                if case let .unauthorized(account) = result { return account }
                return nil
            }
        }
        opening.set(combineLatest(queue: .mainQueue(), combineLatest(queue: .mainQueue(), added), signIn).start(next: { [weak self] added, auth in
            self?.update(entries, added, auth)
        }))
    }

    static func upgrade(of results: [Opened]) -> (progress: Float, running: Bool) {
        var progress: Float = 0, running = false
        for result in results {
            switch result {
            case .ready: progress += 1
            case let .upgrading(value):
                progress += value
                if value > 0 { running = true }
            }
        }
        return (results.isEmpty ? 0 : progress / Float(results.count), running)
    }

    private func update(_ entries: AccountEntries, _ results: [Opened], _ auth: UnauthorizedAccount?) {
        var added: [(AccountRecordId, Account?, Int32)] = []
        for case let .ready(id, account, order) in results { added.append((id, account, order)) }
        guard added.count == results.count else {
            let (progress, running) = Self.upgrade(of: results)
            return host.upgrading(progress, running)
        }

        var state = opened ?? (nil, [], nil), changed = opened == nil, people = Set<Person>()
        for (id, candidate, order) in added {
            guard let account = candidate, people.insert(Person(peerId: account.peerId, isTesting: account.testingEnvironment)).inserted else {
                _ = manager.transaction { $0.updateRecord(id) { _ in nil } }.start()
                continue
            }
            state.accounts.removeAll { $0.0 == account.id }
            state.accounts.append((account.id, account, order))
            backups.set(dropBackup(of: account).start(), forKey: account.id)
            #if !SHARE
            sessions.set(logOutWhenEnded(account).start(), forKey: account.id)
            #endif
            account.resetStateManagement()
            changed = true
        }
        let gone = state.accounts.map { $0.0 }.filter { id in !entries.accounts.contains { $0.id == id } }
        if !gone.isEmpty {
            state.accounts.removeAll { gone.contains($0.0) }
            changed = true
        }
        let primary = state.accounts.first { $0.0 == entries.primary }?.1 ?? state.accounts.first?.1
        if primary !== state.primary {
            state.primary = primary
            changed = true
        }
        if state.currentAuth?.id != entries.auth?.id {
            state.currentAuth?.postbox.clearCaches()
            state.currentAuth = nil
            changed = true
        }
        if let auth {
            state.currentAuth = auth
            changed = true
        }
        if changed { state.accounts.sort { $0.2 < $1.2 } }
        opened = state
        for id in gone {
            backups.set(nil, forKey: id)
            sessions.set(nil, forKey: id)
            closed(id)
        }
        if changed {
            all.set(.single(state.accounts.map { $0.1 }))
            publish(state)
        }
        if entries.accounts.isEmpty && state.currentAuth == nil && access.with({ $0.policy != nil }) { beginSignIn(testing: host.signsInToTest) }
        if (auth != nil || state.primary != nil) && !cleansUp {
            cleansUp = true
            cleanup.set(host.cleanup().start())
        }
    }

    private func logOutWhenEnded(_ account: Account) -> Signal<Void, NoError> {
        account.loggedOut |> filter { $0 } |> take(1) |> mapToSignal { [manager, id = account.id] _ in
            logoutFromAccount(id: id, accountManager: manager, alreadyLoggedOutRemotely: false)
        }
    }

    private func dropBackup(of account: Account) -> Signal<Void, NoError> {
        accountBackupData(postbox: account.postbox) |> mapToSignal { [manager, id = account.id] _ in
            manager.transaction { transaction in
                transaction.updateRecord(id) { record in
                    guard let record else { return nil }
                    let attributes = record.attributes.filter { if case .backupData = $0 { false } else { true } }
                    return AccountRecord(id: record.id, attributes: attributes, temporarySessionId: record.temporarySessionId)
                }
            }
        }
    }
}
