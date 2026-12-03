import InAppSettings
import TelegramCore

func record(_ id: Int32, _ date: Int32) -> MessageSavingRecord {
    MessageSavingRecord(id: String(id), accountPeerId: 7, peerId: 11, messageId: id, date: date, text: String(id))
}
var requests: [(Int64?, Int64?)] = []
let all = DeletedArchiveLocalRead.read(fetch: { cursor, through in
    requests.append((cursor, through))
    if cursor == nil { return .success(.init(records: [record(1, 1)], nextCursor: 2, through: 8, databaseId: "A")) }
    return .success(.init(records: [record(2, 3)], nextCursor: nil, through: 8, databaseId: "A"))
}, isCancelled: { false })
if case let .success(records)? = all {
    precondition(records.map(\.messageId) == [2, 1])
} else { fatalError("all pages must be included") }
precondition(requests.count == 2 && requests[0].1 == nil && requests[1].0 == 2 && requests[1].1 == 8)
let replaced = DeletedArchiveLocalRead.read(fetch: { cursor, _ in
    .success(.init(records: [record(1, 1)], nextCursor: cursor == nil ? 2 : nil, through: 8, databaseId: cursor == nil ? "A" : "B"))
}, isCancelled: { false })
if case .failure? = replaced {} else { fatalError("database replacement must fail") }
var checks = 0
let cancelled = DeletedArchiveLocalRead.read(fetch: { _, _ in
    .success(.init(records: [], nextCursor: 1, through: 8, databaseId: "A"))
}, isCancelled: { checks += 1; return checks == 2 })
precondition(cancelled == nil && checks == 2)
print("deleted archive local read tests passed")
