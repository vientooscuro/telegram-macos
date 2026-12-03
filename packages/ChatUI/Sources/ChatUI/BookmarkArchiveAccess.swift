import InAppSettings
import Postbox
import TelegramCore

enum BookmarkArchiveAccess {
    static func allows(_ state: ArchiveLockSession.State, accountId: AccountRecordId, generation: UInt64? = nil) -> Bool {
        guard generation == nil || state.generation == generation else { return false }
        switch state.status(accountId) {
        case .disabled, .unlocked: return true
        case .unavailable, .locked: return false
        }
    }
}
