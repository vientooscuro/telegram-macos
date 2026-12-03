import InAppSettings
import TelegramCore

struct DeletedArchiveLocalPagination {
    private(set) var records: [MessageSavingRecord] = []
    private(set) var cursor: LocalDeletedMessagesJournal.DisplayCursor?
    private(set) var through: Int64?
    private(set) var databaseId: String?
    private(set) var hasMore = true

    mutating func append(_ page: LocalDeletedMessagesJournal.DisplayPage) -> Bool {
        guard hasMore, databaseId == nil || databaseId == page.databaseId,
              through == nil || through == page.through else { return false }
        if let next = page.nextCursor {
            guard next.sequence <= page.through else { return false }
            if let cursor {
                guard (next.date, next.message, next.namespace, next.sequence) < (cursor.date, cursor.message, cursor.namespace, cursor.sequence) else { return false }
            }
        }
        records.append(contentsOf: page.records)
        cursor = page.nextCursor
        through = page.through
        databaseId = page.databaseId
        hasMore = page.nextCursor != nil
        return true
    }
}
