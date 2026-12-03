import InAppSettings
import TelegramCore

struct DeletedArchiveLocalPagination {
    private(set) var records: [MessageSavingRecord] = []
    private(set) var cursor: Int64?
    private(set) var through: Int64?
    private(set) var databaseId: String?
    private(set) var hasMore = true

    mutating func append(_ page: LocalDeletedMessagesJournal.Page) -> Bool {
        guard hasMore, databaseId == nil || databaseId == page.databaseId,
              through == nil || through == page.through else { return false }
        if let next = page.nextCursor, next <= (cursor ?? 0) || next > page.through { return false }
        records.append(contentsOf: page.records)
        records.sort { lhs, rhs in
            lhs.date == rhs.date ? lhs.messageId > rhs.messageId : lhs.date > rhs.date
        }
        cursor = page.nextCursor
        through = page.through
        databaseId = page.databaseId
        hasMore = page.nextCursor != nil
        return true
    }
}
