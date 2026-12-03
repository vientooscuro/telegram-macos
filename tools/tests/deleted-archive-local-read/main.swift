import InAppSettings
import TelegramCore

func record(_ id: Int32, _ date: Int32) -> MessageSavingRecord {
    MessageSavingRecord(id: String(id), accountPeerId: 7, peerId: 11, messageId: id, date: date, text: String(id))
}
func page(_ id: String, _ cursor: LocalDeletedMessagesJournal.DisplayCursor?, _ through: Int64, _ records: [MessageSavingRecord]) -> LocalDeletedMessagesJournal.DisplayPage {
    .init(records: records, nextCursor: cursor, through: through, databaseId: id)
}
let cursor = LocalDeletedMessagesJournal.DisplayCursor(date: 3, message: 2, namespace: 0, sequence: 2)
var scan = DeletedArchiveLocalPagination()
precondition(scan.hasMore && scan.cursor == nil && scan.through == nil)
precondition(scan.append(page("A", cursor, 8, [record(2, 3)])))
precondition(scan.cursor == cursor && scan.through == 8 && scan.records.map(\.messageId) == [2])
precondition(!scan.append(page("B", nil, 8, [record(3, 9)])))
precondition(!scan.append(page("A", cursor, 8, [record(3, 9)])))
precondition(!scan.append(page("A", nil, 9, [record(3, 9)])))
precondition(scan.records.map(\.messageId) == [2])
precondition(scan.append(page("A", nil, 8, [record(1, 1)])))
precondition(scan.records.map(\.messageId) == [2, 1] && !scan.hasMore)
precondition(!scan.append(page("A", nil, 8, [])))
print("deleted archive local pagination tests passed")
