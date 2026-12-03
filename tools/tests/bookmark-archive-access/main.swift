import Foundation
struct AccountRecordId: Equatable { let value: Int }
struct ArchiveLockSession {
    enum Status { case disabled, unlocked, locked, unavailable }
    struct State {
        let generation: UInt64
        let value: Status
        func status(_ accountId: AccountRecordId) -> Status { value }
    }
}
let account = AccountRecordId(value: 1)
func check(_ value: Bool) { if !value { fatalError("archive permission mismatch") } }
check(BookmarkArchiveAccess.allows(.init(generation: 1, value: .disabled), accountId: account))
check(BookmarkArchiveAccess.allows(.init(generation: 1, value: .unlocked), accountId: account, generation: 1))
check(!BookmarkArchiveAccess.allows(.init(generation: 1, value: .locked), accountId: account))
check(!BookmarkArchiveAccess.allows(.init(generation: 1, value: .unavailable), accountId: account))
check(!BookmarkArchiveAccess.allows(.init(generation: 2, value: .unlocked), accountId: account, generation: 1))
print("bookmark archive access passed")
