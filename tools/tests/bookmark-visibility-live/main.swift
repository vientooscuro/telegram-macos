import Foundation
struct AccountRecordId: Equatable { let value: Int }
struct Account { let id: AccountRecordId; let postbox = MockPostbox() }
struct AppConfiguration {
    let frozen: Bool
    static let defaultValue = AppConfiguration(frozen: false)
    func getGeneralValue(_ key: String, orElse: Int32) -> Int32 { frozen ? 1 : 0 }
}
struct PreferencesKeys { static let appConfiguration: Int32 = 14 }
struct MockEntry {
    let frozen: Bool
    func get<T>(_ type: T.Type) -> T? { AppConfiguration(frozen: frozen) as? T }
}
struct MockView { let values: [Int32: MockEntry] }
final class MockPostbox {
    let promise = ValuePromise(false, ignoreRepeated: true)
    func preferencesView(keys: [Int32]) -> Signal<MockView, NoError> {
        return promise.get() |> map { MockView(values: [14: MockEntry(frozen: $0)]) }
    }
}
struct HiddenChatsVisibility: Equatable { let hidden: Bool }
final class HiddenChatsContext {
    static let shared = HiddenChatsContext()
    static func context(for account: Account) -> HiddenChatsContext { shared }
    let promise = ValuePromise<HiddenChatsVisibility>(ignoreRepeated: true)
    let visibilityLoaded = ValuePromise(false, ignoreRepeated: true)
    var currentIfLoaded: HiddenChatsVisibility?
    var visibility: Signal<HiddenChatsVisibility, NoError> { promise.get() }
    VISIBILITY_WHEN_LOADED
}
final class ArchiveLockSession {
    enum Status: Equatable { case disabled, unlocked, locked, unavailable }
    struct State: Equatable {
        let generation: UInt64
        let value: Status
        func status(_ id: AccountRecordId) -> Status { value }
    }
    let promise = ValuePromise(State(generation: 1, value: .disabled), ignoreRepeated: true)
    var changes: Signal<State, NoError> { promise.get() }
}
final class SharedContext {
    let account = Account(id: .init(value: 1))
    let promise: Promise<(primary: Account?, accounts: [Int])>
    init() { promise = Promise((primary: account, accounts: [])) }
    var activeAccounts: Signal<(primary: Account?, accounts: [Int]), NoError> { promise.get() }
}
protocol AccountContextProtocol { var account: Account { get }; var sharedContext: SharedContext { get }; var isFrozen: Bool { get } }
struct Context: AccountContextProtocol {
    let sharedContext = SharedContext()
    var account: Account { sharedContext.account }
    var isFrozen: Bool { false }
}
enum Action { case archiveLockSession }
enum AppActions {
    static let archive = ArchiveLockSession()
    static func perform(_ action: Action, _ context: any AccountContextProtocol) -> ArchiveLockSession? { archive }
}
final class ChatUIHooks {
    static let shared = ChatUIHooks()
    let promise = ValuePromise(false, ignoreRepeated: true)
    func appIsLocked() -> Signal<Bool, NoError>? { promise.get() }
}
enum FastSettings {
    static let promise = ValuePromise(true, ignoreRepeated: true)
    static var messageBookmarksChanged: Signal<Bool, NoError> { promise.get() }
}
func check(_ condition: Bool, _ label: String) { if !condition { fatalError(label) } }
let context = Context()
let scope = BookmarkAccessScope(context: context)
let hidden = HiddenChatsContext.shared
hidden.promise.set(.init(hidden: false))
check(scope.token() == nil, "unloaded must fail closed")
hidden.currentIfLoaded = .init(hidden: false)
hidden.visibilityLoaded.set(true)
let initial = scope.token()!
hidden.currentIfLoaded = .init(hidden: true)
hidden.promise.set(.init(hidden: true))
check(!scope.permits(initial), "hiding must invalidate stale result")
let first = scope.token()!
let result = BookmarkNavigationToken(rowId: "1_0_23", access: first, archiveGeneration: 7)
check(BookmarkNavigationToken(result.value) == result, "navigation token roundtrip")
hidden.currentIfLoaded = .init(hidden: false)
hidden.promise.set(.init(hidden: false))
check(!scope.permits(first), "revealing must invalidate stale result")
check(BookmarkNavigationToken(result.value).map { scope.permits($0.access) } == false, "delayed result must remain rejected")
for action in ["edit", "remove", "save", "cancel"] {
    check(!result.isCurrent(rowId: result.rowId, archiveGeneration: 7, permits: scope.permits), "stale \(action) must be rejected")
}
let fresh = BookmarkNavigationToken(rowId: result.rowId, access: scope.token()!, archiveGeneration: 8)
check(fresh.isCurrent(rowId: result.rowId, archiveGeneration: 8, permits: scope.permits), "fresh editor token")
check(!fresh.isCurrent(rowId: "other", archiveGeneration: 8, permits: scope.permits), "different row rejected")
check(!fresh.isCurrent(rowId: result.rowId, archiveGeneration: 9, permits: scope.permits), "relocked archive rejected")
check(BookmarkNavigationToken("|3|1") == nil && BookmarkNavigationToken("1|bad|1") == nil, "malformed result")
let second = scope.token()!
ChatUIHooks.shared.promise.set(true)
ChatUIHooks.shared.promise.set(false)
check(!scope.permits(second), "lock and unlock must invalidate stale result")
let third = scope.token()!
context.sharedContext.promise.set(.single((primary: Account(id: .init(value: 2)), accounts: [])))
context.sharedContext.promise.set(.single((primary: context.account, accounts: [])))
check(!scope.permits(third), "account change must invalidate stale result")
print("bookmark visibility live passed")

let beforeFreeze = scope.token()!
context.account.postbox.promise.set(true)
context.account.postbox.promise.set(false)
check(!scope.permits(beforeFreeze), "freeze and unfreeze invalidate stale access")
let navigation = BookmarkNavigationToken(rowId: "1_0_23", access: scope.token()!, archiveGeneration: 7)
let revisions = Atomic<UInt64>(value: 0)
let firstEditor = BookmarkEditorToken(navigation: navigation, revision: revisions.modify { $0 &+ 1 })
_ = revisions.modify { $0 &+ 1 }
let secondEditor = BookmarkEditorToken(navigation: navigation, revision: revisions.modify { $0 &+ 1 })
check(BookmarkEditorToken(firstEditor.value) == firstEditor, "editor token roundtrip")
check(firstEditor != secondEditor, "reopened editor has distinct revision")
for action in ["save", "cancel"] {
    check(!firstEditor.isCurrent(navigation: secondEditor.navigation, revision: secondEditor.revision), "stale editor \(action) rejected")
}
check(!revisions.with { $0 == firstEditor.revision }, "queued stale editor transaction rejected")
print("bookmark freeze and editor revision passed")
