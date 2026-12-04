import Foundation
import ObjectiveC

public final class LocalMessageRestoreAccessGate: NSObject {
    private final class WeakGate {
        weak var gate: LocalMessageRestoreAccessGate?
        init(_ gate: LocalMessageRestoreAccessGate) { self.gate = gate }
    }
    private static let coordinator = NSObject()
    private static var gates: [WeakGate] = []
    private static var generation: UInt64 = 0
    private var valid = true
    private let validate: () -> Bool

    public override convenience init() {
        self.init(validate: { true })
    }

    public init(validate: @escaping () -> Bool) {
        self.validate = validate
        super.init()
        objc_sync_enter(Self.coordinator)
        Self.gates.removeAll { $0.gate == nil }
        Self.gates.append(WeakGate(self))
        objc_sync_exit(Self.coordinator)
    }

    public static func acquire(ifAllowed: () -> Bool, validate: @escaping () -> Bool) -> LocalMessageRestoreAccessGate? {
        guard Thread.isMainThread else { return nil }
        objc_sync_enter(coordinator)
        let snapshot = generation
        objc_sync_exit(coordinator)
        guard ifAllowed() else { return nil }
        objc_sync_enter(coordinator)
        defer { objc_sync_exit(coordinator) }
        guard generation == snapshot else { return nil }
        return LocalMessageRestoreAccessGate(validate: validate)
    }

    public static func withAccessMutation<T>(_ action: () throws -> T) rethrows -> T {
        objc_sync_enter(coordinator)
        defer { objc_sync_exit(coordinator) }
        generation &+= 1
        gates.removeAll { $0.gate == nil }
        for entry in gates { entry.gate?.invalidate() }
        return try action()
    }

    public func invalidate() {
        objc_sync_enter(self)
        valid = false
        objc_sync_exit(self)
    }

    public var isValid: Bool {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        return valid
    }

    func commit(_ action: () throws -> Void) throws {
        objc_sync_enter(Self.coordinator)
        defer { objc_sync_exit(Self.coordinator) }
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        guard valid && validate() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
        try action()
    }
}
