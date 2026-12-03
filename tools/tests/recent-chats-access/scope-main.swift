import Foundation
struct AccountRecordId: Equatable { let value: Int }
struct PeerId: Hashable { let value: Int }
struct MockEntry { let frozen: Bool; func get<T>(_ type: T.Type) -> T? { AppConfiguration(frozen: frozen) as? T } }
struct MockView { let values: [Int: MockEntry] }
final class MockPostbox {
    let frozen = ValuePromise(false, ignoreRepeated: true)
    func preferencesView(keys: [Int]) -> Signal<MockView, NoError> { frozen.get() |> map { MockView(values: [14: MockEntry(frozen: $0)]) } }
}
struct AppConfiguration { let frozen: Bool; static let defaultValue = AppConfiguration(frozen: false); func getGeneralValue(_ key: String, orElse: Int32) -> Int32 { frozen ? 1 : 0 } }
struct PreferencesKeys { static let appConfiguration = 14 }
final class Account { let id: AccountRecordId; let postbox = MockPostbox(); init(_ id: Int) { self.id = .init(value: id) } }
struct ActiveAccounts: Equatable { let primary: Account?; static func == (lhs: Self, rhs: Self) -> Bool { lhs.primary?.id == rhs.primary?.id } }
final class SharedContext {
    let accounts: ValuePromise<ActiveAccounts>
    init(_ account: Account) { accounts = ValuePromise(ActiveAccounts(primary: account)) }
    var activeAccounts: Signal<ActiveAccounts, NoError> { accounts.get() }
}
protocol AccountContextProtocol: AnyObject { var account: Account { get }; var sharedContext: SharedContext { get }; var isCurrent: Bool { get }; var isSupport: Bool { get }; var isExternal: Bool { get }; var isFrozen: Bool { get } }
final class Context: AccountContextProtocol {
    let account = Account(1)
    lazy var sharedContext = SharedContext(account)
    var isCurrent = true
    var isSupport = false
    var isExternal = false
    var isFrozen = false
}
struct RecentChatLocation {}
struct AppAction<Input, Output> { let name: String; init(_ name: String) { self.name = name } }
final class ArchiveLockSession {
    enum Status: Equatable { case unavailable, disabled, locked, unlocked }
    struct State: Equatable { var generation: UInt64 = 0; var value: Status = .disabled; func status(_ id: AccountRecordId) -> Status { value } }
    let identity = UUID()
    let promise = ValuePromise(State(), ignoreRepeated: true)
    var state = State()
    var changes: Signal<State, NoError> { promise.get() }
}
extension AppAction where Input == Void, Output == ArchiveLockSession { static var archiveLockSession: Self { .init("archiveLock.session") } }
extension AppAction where Input == Void, Output == Signal<Set<PeerId>, NoError> { static var archiveLockProtectedPeers: Self { .init("archiveLock.protectedPeers") } }
enum AppActions {
    static var session = ArchiveLockSession()
    static let protectedPeers = ValuePromise<Set<PeerId>>([], ignoreRepeated: true)
    static var protectedOverride: Signal<Set<PeerId>, NoError>?
    static let lock = ValuePromise(false, ignoreRepeated: true)
    static var unlocked = true
    static var guardedRequest: (() -> Void)?
    static var guardedHookAvailable = false
    static func perform(_ action: AppAction<(PeerId, () -> Bool, () -> Void), Void>, _ context: any AccountContextProtocol, _ input: (PeerId, () -> Bool, () -> Void)) -> Void? {
        guard guardedHookAvailable else { return nil }
        guardedRequest = { if input.1() { input.2() } }
        return ()
    }
    static func perform<T>(_ action: AppAction<Void, T>, _ context: any AccountContextProtocol) -> T? {
        switch action.name {
        case "archiveLock.session": return session as? T
        case "archiveLock.protectedPeers": return (protectedOverride ?? protectedPeers.get()) as? T
        case "recentChats.appUnlocked": return unlocked as? T
        case "recentChats.appLockChanges": return lock.get() as? T
        default: return nil
        }
    }
}
enum FastSettings {
    static var recentChatsMenu = true
    static let enabled = ValuePromise(true, ignoreRepeated: true)
    static var recentChatsMenuChanged: Signal<Bool, NoError> { enabled.get() }
}
struct Visibility: Equatable { let hidden: Bool; let isPrivate: Bool }
func check(_ condition: Bool, _ reason: String) { if !condition { fatalError(reason) } }
let sequencer = RecentChatRecordSequencer()
let first = sequencer.begin(accountId: 1)
let second = sequencer.begin(accountId: 1)
var recorded: [String] = []
var completeFirst: (() -> Void)?
sequencer.resolve(accountId: 1, id: second, operation: { done in recorded.append("B"); done() })
check(recorded.isEmpty, "later visit waits for earlier readiness")
sequencer.resolve(accountId: 1, id: first, operation: { done in recorded.append("A"); completeFirst = done })
check(recorded == ["A"], "later visit waits for earlier commit")
completeFirst?()
check(recorded == ["A", "B"], "visits record in event order")
let cancelled = sequencer.begin(accountId: 1)
let afterCancel = sequencer.begin(accountId: 1)
sequencer.resolve(accountId: 1, id: afterCancel, operation: { done in recorded.append("C"); done() })
sequencer.resolve(accountId: 1, id: cancelled, operation: nil)
check(recorded == ["A", "B", "C"], "cancelled event must not block following visit")
let context = Context()
let delayedProtected = ValuePromise<Set<PeerId>>(ignoreRepeated: true)
AppActions.protectedOverride = delayedProtected.get()
let delayedVisibility = ValuePromise(Visibility(hidden: false, isPrivate: false), ignoreRepeated: true)
let delayedScope = RecentChatsAccessScope(context: context, visibility: delayedVisibility.get(), permitsVisibility: { !$0.isPrivate })
var delayedResult: (Bool, Bool)?
let delayedObserver = (combineLatest(delayedScope.ready, delayedScope.cancelled) |> filter { $0.0 || $0.1 } |> take(1)).start(next: { delayedResult = ($0, $1) })
RunLoop.main.run(until: Date().addingTimeInterval(2.1))
check(delayedResult == nil, "slow protected state must not time out")
delayedProtected.set([])
check(delayedResult?.0 == true && delayedResult?.1 == false, "slow valid state becomes ready")
delayedObserver.dispose()
let waitingProtected = ValuePromise<Set<PeerId>>(ignoreRepeated: true)
AppActions.protectedOverride = waitingProtected.get()
let waitingScope = RecentChatsAccessScope(context: context, visibility: delayedVisibility.get(), permitsVisibility: { !$0.isPrivate })
var waitingCancelled = false
let waitingObserver = waitingScope.cancelled.start(next: { waitingCancelled = $0 })
AppActions.lock.set(true)
AppActions.lock.set(false)
check(waitingCancelled, "scope invalidation must cancel unresolved readiness")
waitingObserver.dispose()
AppActions.protectedOverride = .complete()
let emptyScope = RecentChatsAccessScope(context: context, visibility: delayedVisibility.get(), permitsVisibility: { !$0.isPrivate })
var emptyCancelled = false
let emptyObserver = emptyScope.cancelled.start(next: { emptyCancelled = $0 })
check(emptyCancelled, "completed protected stream without value must cancel")
emptyObserver.dispose()
AppActions.protectedOverride = nil
let unloaded = ValuePromise<Visibility>(ignoreRepeated: true)
let unloadedScope = RecentChatsAccessScope(context: context, visibility: unloaded.get(), permitsVisibility: { !$0.isPrivate })
check(unloadedScope.capture(context: context) == nil, "unloaded hidden state must fail closed")
unloaded.set(Visibility(hidden: false, isPrivate: false))
check(unloadedScope.capture(context: context) != nil, "loaded hidden state becomes available")
let visibility = ValuePromise(Visibility(hidden: false, isPrivate: false), ignoreRepeated: true)
let scope = RecentChatsAccessScope(context: context, visibility: visibility.get(), permitsVisibility: { !$0.isPrivate })
let initial = scope.capture(context: context)!
visibility.set(Visibility(hidden: true, isPrivate: false))
visibility.set(Visibility(hidden: false, isPrivate: false))
check(!initial.isValid(context: context), "hidden change invalidates token")
let beforeLock = scope.capture(context: context)!
AppActions.unlocked = false
AppActions.lock.set(true)
AppActions.unlocked = true
AppActions.lock.set(false)
check(!beforeLock.isValid(context: context), "lock and unlock invalidate token")
let beforeToggle = scope.capture(context: context)!
FastSettings.recentChatsMenu = false
FastSettings.enabled.set(false)
FastSettings.recentChatsMenu = true
FastSettings.enabled.set(true)
check(!beforeToggle.isValid(context: context), "feature toggle invalidates token")
let beforeSwitch = scope.capture(context: context)!
context.sharedContext.accounts.set(ActiveAccounts(primary: Account(2)))
context.sharedContext.accounts.set(ActiveAccounts(primary: context.account))
check(!beforeSwitch.isValid(context: context), "account changes invalidate token")
let beforeFreeze = scope.capture(context: context)!
context.account.postbox.frozen.set(true)
context.account.postbox.frozen.set(false)
check(!beforeFreeze.isValid(context: context), "freeze and unfreeze invalidate token")
let beforeProtected = scope.capture(context: context)!
check(beforeProtected.allows(peerId: PeerId(value: 9)), "unprotected peer allowed")
AppActions.protectedPeers.set([PeerId(value: 9)])
check(!beforeProtected.allows(peerId: PeerId(value: 9)), "delayed navigation must reject peer moved into archive")
let whileProtected = scope.capture(context: context)!
check(!whileProtected.allows(peerId: PeerId(value: 9)), "new navigation must reject protected peer")
AppActions.protectedPeers.set([])
check(!beforeProtected.isValid(context: context), "archive membership changes invalidate token")
let guarded = scope.capture(context: context)!
var dismissCount = 0
let guardedObserver = guarded.changes(context: context, peerId: PeerId(value: 9)).start(next: { allowed in
    if !allowed { dismissCount += 1 }
})
AppActions.lock.set(true)
AppActions.lock.set(false)
RunLoop.main.run(until: Date().addingTimeInterval(0.1))
check(dismissCount > 0, "guarded prompt receives invalidation after lock and unlock")
guardedObserver.dispose()
let archiveGuard = scope.capture(context: context)!
var opened = false
withGuardedArchivePeerAccess(context: context, peerId: PeerId(value: 9), canNavigate: { archiveGuard.isValid(context: context) && archiveGuard.allows(peerId: PeerId(value: 9)) }, open: { opened = true })
check(!opened && AppActions.guardedRequest == nil, "missing guarded archive hook must fail closed")
AppActions.guardedHookAvailable = true
withGuardedArchivePeerAccess(context: context, peerId: PeerId(value: 9), canNavigate: { archiveGuard.isValid(context: context) && archiveGuard.allows(peerId: PeerId(value: 9)) }, open: { opened = true })
AppActions.protectedPeers.set([PeerId(value: 9)])
AppActions.guardedRequest?()
check(!opened, "delayed guarded archive callback must not open after protection")
AppActions.protectedPeers.set([])
let beforeRelock = scope.capture(context: context)!
AppActions.session.state.generation += 1
AppActions.session.state.value = .locked
AppActions.session.promise.set(AppActions.session.state)
AppActions.session.state.value = .unlocked
AppActions.session.promise.set(AppActions.session.state)
check(!beforeRelock.isValid(context: context), "archive relock invalidates token")
print("recent scope signal tests passed")
