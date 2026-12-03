import InAppSettings
import TelegramCore

func record(_ id: Int32, _ date: Int32) -> MessageSavingRecord {
    MessageSavingRecord(id: String(id), accountPeerId: 7, peerId: 11, messageId: id, date: date, text: String(id))
}
func page(_ id: String, _ cursor: Int64?, _ through: Int64, _ records: [MessageSavingRecord]) -> LocalDeletedMessagesJournal.Page {
    .init(records: records, nextCursor: cursor, through: through, databaseId: id)
}
var scan = DeletedArchiveLocalPagination()
precondition(scan.hasMore && scan.cursor == nil && scan.through == nil)
precondition(scan.append(page("A", 2, 8, [record(1, 1)])))
precondition(scan.cursor == 2 && scan.through == 8 && scan.records.map(\.messageId) == [1])
precondition(!scan.append(page("B", nil, 8, [record(3, 9)])))
precondition(!scan.append(page("A", 2, 8, [record(3, 9)])))
precondition(!scan.append(page("A", nil, 9, [record(3, 9)])))
precondition(scan.records.map(\.messageId) == [1])
precondition(scan.append(page("A", nil, 8, [record(2, 3)])))
precondition(scan.records.map(\.messageId) == [2, 1] && !scan.hasMore)
precondition(!scan.append(page("A", nil, 8, [])))
print("deleted archive local pagination tests passed")
