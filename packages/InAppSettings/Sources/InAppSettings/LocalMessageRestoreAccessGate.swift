import Foundation
import ObjectiveC

public final class LocalMessageRestoreAccessGate: NSObject {
    private var valid = true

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
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        guard valid else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
        try action()
    }
}
