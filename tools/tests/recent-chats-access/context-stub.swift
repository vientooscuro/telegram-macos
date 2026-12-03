import Foundation

public struct AccountRecordId: Equatable { let int64: Int64 }
public final class FakeAccount { let id = AccountRecordId(int64: 1) }
public protocol AccountContextProtocol: AnyObject {
    var account: FakeAccount { get }
    var isCurrent: Bool { get }
    var isSupport: Bool { get }
    var isExternal: Bool { get }
    var isFrozen: Bool { get }
}
public final class FakeContext: AccountContextProtocol {
    public let account = FakeAccount()
    public var isCurrent = true
    public var isSupport = false
    public var isExternal = false
    public var isFrozen = false
}
public struct RecentChatLocation {}
public struct PeerId: Hashable {}
public enum NoError: Error {}
public struct Signal<Value, ErrorType: Error> {
    static func single(_ value: Value) -> Self { Self() }
}
infix operator |>: AdditionPrecedence
func |> <A, B>(value: A, transform: (A) -> B) -> B { transform(value) }
func deliverOnMainQueue<T, E>(_ signal: Signal<T, E>) -> Signal<T, E> { signal }
func map<T, U, E>(_ transform: @escaping (T) -> U) -> (Signal<T, E>) -> Signal<U, E> { { _ in Signal<U, E>() } }
public struct AppAction<Input, Output> {
    let name: String
    init(_ name: String) { self.name = name }
}
public enum FastSettings { public static var recentChatsMenu = true }
public final class ArchiveLockSession {
    public enum Status { case unavailable, disabled, locked, unlocked }
    public struct State {
        var generation: UInt64 = 0
        var value: Status = .unavailable
        func status(_ id: AccountRecordId) -> Status { value }
    }
    public let identity = UUID()
    public var state = State()
}
public extension AppAction where Input == Void, Output == ArchiveLockSession {
    static var archiveLockSession: Self { .init("archiveLock.session") }
}
public enum AppActions {
    public static var session: ArchiveLockSession?
    public static var unlocked = true
    public static func perform<Output>(_ action: AppAction<Void, Output>, _ context: any AccountContextProtocol) -> Output? {
        if action.name == "archiveLock.session" { return session as? Output }
        if action.name == "recentChats.appUnlocked" { return unlocked as? Output }
        return nil
    }
}
