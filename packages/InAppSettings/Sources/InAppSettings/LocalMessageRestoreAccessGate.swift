import Foundation

public final class LocalMessageRestoreAccessGate: NSObject {
    private final class WeakGate {
        weak var gate: LocalMessageRestoreAccessGate?
        init(_ gate: LocalMessageRestoreAccessGate) { self.gate = gate }
    }
    private static let coordinator = NSRecursiveLock()
    private let validity = NSRecursiveLock()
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
        Self.coordinator.lock()
        Self.gates.removeAll { $0.gate == nil }
        Self.gates.append(WeakGate(self))
        Self.coordinator.unlock()
    }

    public static func acquire(ifAllowed: () -> Bool, validate: @escaping () -> Bool) -> LocalMessageRestoreAccessGate? {
        guard Thread.isMainThread else { return nil }
        coordinator.lock()
        let snapshot = generation
        coordinator.unlock()
        guard ifAllowed() else { return nil }
        coordinator.lock()
        defer { coordinator.unlock() }
        guard generation == snapshot else { return nil }
        return LocalMessageRestoreAccessGate(validate: validate)
    }

    public static func withAccessMutation<T>(_ action: () throws -> T) rethrows -> T {
        coordinator.lock()
        defer { coordinator.unlock() }
        generation &+= 1
        gates.removeAll { $0.gate == nil }
        for entry in gates { entry.gate?.invalidate() }
        return try action()
    }

    public func invalidate() {
        validity.lock()
        valid = false
        validity.unlock()
    }

    public var isValid: Bool {
        validity.lock()
        defer { validity.unlock() }
        return valid
    }

    #if os(macOS)
    func commit(_ action: () throws -> Void) throws {
        Self.coordinator.lock()
        defer { Self.coordinator.unlock() }
        validity.lock()
        defer { validity.unlock() }
        guard valid && validate() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
        try action()
    }
    #endif
}
