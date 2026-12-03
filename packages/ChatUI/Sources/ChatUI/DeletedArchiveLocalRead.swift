import InAppSettings
import TelegramCore

enum DeletedArchiveLocalRead {
    static func read(fetch: (Int64?, Int64?) -> Result<LocalDeletedMessagesJournal.Page, LocalDeletedMessagesJournal.StorageError>, isCancelled: () -> Bool) -> Result<[MessageSavingRecord], LocalDeletedMessagesJournal.StorageError>? {
        var records: [MessageSavingRecord] = []
        var cursor: Int64?
        var through: Int64?
        var databaseId: String?
        repeat {
            guard !isCancelled() else { return nil }
            switch fetch(cursor, through) {
            case let .success(page):
                guard databaseId == nil || databaseId == page.databaseId else { return .failure(.unavailable) }
                records.append(contentsOf: page.records)
                cursor = page.nextCursor
                through = page.through
                databaseId = page.databaseId
            case .failure:
                return .failure(.unavailable)
            }
        } while cursor != nil
        guard !isCancelled() else { return nil }
        return .success(records.sorted { lhs, rhs in
            lhs.date == rhs.date ? lhs.messageId > rhs.messageId : lhs.date > rhs.date
        })
    }
}
