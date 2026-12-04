import Foundation
import SQLite3
import TelegramCore

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
let journal = LocalEditHistoryJournal()
if case .success = journal.backupSnapshot(account: 1) { fatalError("unstarted journal must fail") }
journal.start(in: directory)
func edit(_ id: String, _ account: Int64, _ text: String) -> MessageSavingRecord {
    MessageSavingRecord(id: id, accountPeerId: account, peerId: 42, messageId: 1, date: 10, text: text, kind: .edited)
}
journal.append(edit("a", 1, "first"))
journal.append(edit("b", 2, "other account"))
journal.append(edit("c", 1, "second"))
switch journal.backupSnapshot(account: 1) {
case let .success(snapshot):
    precondition(snapshot.records.map(\.id) == ["a", "c"])
    precondition(journal.isBackupSnapshotCurrent(snapshot.revision))
    journal.append(edit("d", 1, "third"))
    precondition(!journal.isBackupSnapshotCurrent(snapshot.revision))
case .failure: fatalError("started journal snapshot failed")
}
let corruptDirectory = directory.appendingPathComponent("corrupt")
try FileManager.default.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
try Data("broken json".utf8).write(to: corruptDirectory.appendingPathComponent("message-edit-history-v1.json"))
let corrupt = LocalEditHistoryJournal()
corrupt.start(in: corruptDirectory)
if case .success = corrupt.backupSnapshot(account: 1) { fatalError("corrupt history must not be exported as empty") }
corrupt.append(edit("queued-edit", 1, "queued"))
precondition(!corrupt.flush())
let corruptFile = corruptDirectory.appendingPathComponent("message-edit-history-v1.json")
let brokenBytes = try Data(contentsOf: corruptFile)
precondition(brokenBytes == Data("broken json".utf8))
try JSONEncoder().encode([MessageSavingRecord]()).write(to: corruptFile, options: .atomic)
precondition(corrupt.flush())
let recovered = try corrupt.backupSnapshot(account: 1).get()
precondition(recovered.records.map(\.id) == ["queued-edit"])
let largeDirectory = directory.appendingPathComponent("large")
try FileManager.default.createDirectory(at: largeDirectory, withIntermediateDirectories: true)
let original = (0..<5100).map { i in MessageSavingRecord(id: "history-\(i)", accountPeerId: i == 5099 ? 2 : 1, peerId: 42, messageId: 1, date: Int32(i), text: "version-\(i)", kind: .edited) }
try JSONEncoder().encode(original).write(to: largeDirectory.appendingPathComponent("message-edit-history-v1.json"))
let largeJournal = LocalEditHistoryJournal()
largeJournal.start(in: largeDirectory)
if case .success = largeJournal.backupSnapshot(account: 1) { fatalError("large snapshot must not allocate all records") }
var cursor: Int64?
var through: Int64?
var revision: Int?
var backupCount = 0
repeat {
    let page = try largeJournal.backupPage(account: 1, after: cursor, through: through, revision: revision, limit: 128).get()
    backupCount += page.records.count
    cursor = page.nextCursor
    through = page.through
    revision = page.revision
} while cursor != nil
precondition(backupCount == 5099)
let backupPeers = try largeJournal.backupPeers(account: 1, isCancelled: { false })?.get()
precondition(backupPeers == [42])
precondition(largeJournal.backupPeers(account: 1, isCancelled: { true }) == nil)
precondition(largeJournal.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 5099)
largeJournal.append(MessageSavingRecord(id: "latest", accountPeerId: 1, peerId: 42, messageId: 1, date: 5101, text: "new", kind: .edited))
largeJournal.flush()
let reopened = LocalEditHistoryJournal()
reopened.start(in: largeDirectory)
let reopenedPage = try reopened.backupPage(account: 1, limit: 1).get()
precondition(reopenedPage.records.count == 1)
precondition(reopened.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 5100)
let reopenedTwo = try reopened.backupSnapshot(account: 2).get()
precondition(reopenedTwo.records.count == 1)
precondition(reopened.hasEdits(account: 1, peer: 42, namespace: 0, message: 1))
reopened.remove(id: "history-0", account: 1, peer: 42, namespace: 0, message: 1)
reopened.flush()
precondition(reopened.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 5099)
let reopenedAgain = LocalEditHistoryJournal()
reopenedAgain.start(in: largeDirectory)
precondition(reopenedAgain.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 5099)
precondition(!reopenedAgain.hasEdits(account: 1, peer: 42, namespace: 0, message: 99))
var writer: OpaquePointer?
let editPath = largeDirectory.appendingPathComponent("message-deleted-history-v2.sqlite3").path
precondition(sqlite3_open(editPath, &writer) == SQLITE_OK)
precondition(sqlite3_exec(writer, "begin immediate", nil, nil, nil) == SQLITE_OK)
precondition(reopenedAgain.hasEdits(account: 1, peer: 42, namespace: 0, message: 1))
precondition(sqlite3_exec(writer, "rollback", nil, nil, nil) == SQLITE_OK)
precondition(sqlite3_close(writer) == SQLITE_OK)
let updatedLegacy = original + [MessageSavingRecord(id: "legacy-new", accountPeerId: 1, peerId: 42, messageId: 1, date: 5200, text: "legacy later", kind: .edited)]
try JSONEncoder().encode(updatedLegacy).write(to: largeDirectory.appendingPathComponent("message-edit-history-v1.json"), options: .atomic)
precondition(reopenedAgain.flush())
let afterLegacyUpdate = reopenedAgain.edits(account: 1, peer: 42, namespace: 0, message: 1)
precondition(!afterLegacyUpdate.contains { $0.id == "history-0" })
precondition(afterLegacyUpdate.contains { $0.id == "legacy-new" })
let externalDirectory = directory.appendingPathComponent("external")
try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true)
let firstJournal = LocalEditHistoryJournal()
firstJournal.start(in: externalDirectory)
firstJournal.append(edit("first-external", 1, "one"))
firstJournal.flush()
let firstPage = try firstJournal.backupPage(account: 1, limit: 1).get()
let secondJournal = LocalEditHistoryJournal()
secondJournal.start(in: externalDirectory)
secondJournal.append(edit("second-external", 1, "two"))
secondJournal.flush()
precondition(!firstJournal.isBackupSnapshotCurrent(firstPage.revision))
if case .success = firstJournal.backupPage(account: 1, after: firstPage.nextCursor, through: firstPage.through, revision: firstPage.revision, limit: 1) { fatalError("external change must invalidate snapshot") }
let concurrentDirectory = directory.appendingPathComponent("concurrent")
try FileManager.default.createDirectory(at: concurrentDirectory, withIntermediateDirectories: true)
let firstWriter = LocalEditHistoryJournal()
let secondWriter = LocalEditHistoryJournal()
firstWriter.start(in: concurrentDirectory)
precondition(firstWriter.flush())
secondWriter.start(in: concurrentDirectory)
precondition(secondWriter.flush())
let writers = DispatchGroup()
for (writer, identifier) in [(firstWriter, "same-a"), (secondWriter, "same-b")] {
    writers.enter()
    DispatchQueue.global().async {
        writer.append(edit(identifier, 1, "same text"))
        _ = writer.flush()
        writers.leave()
    }
}
writers.wait()
precondition(firstWriter.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 1)
let conflictDirectory = directory.appendingPathComponent("conflict")
try FileManager.default.createDirectory(at: conflictDirectory, withIntermediateDirectories: true)
let conflictFile = conflictDirectory.appendingPathComponent("message-edit-history-v1.json")
let conflictOriginal = try JSONEncoder().encode([edit("immutable-id", 1, "original")])
try conflictOriginal.write(to: conflictFile)
let conflictJournal = LocalEditHistoryJournal()
conflictJournal.start(in: conflictDirectory)
precondition(conflictJournal.flush())
let conflictChanged = try JSONEncoder().encode([edit("immutable-id", 1, "changed")])
try conflictChanged.write(to: conflictFile, options: .atomic)
precondition(!conflictJournal.flush())
let preservedConflict = try Data(contentsOf: conflictFile)
precondition(preservedConflict == conflictChanged)
try conflictOriginal.write(to: conflictFile, options: .atomic)
precondition(conflictJournal.flush())
precondition(conflictJournal.edits(account: 1, peer: 42, namespace: 0, message: 1).first?.text == "original")
let duplicateDirectory = directory.appendingPathComponent("duplicate")
try FileManager.default.createDirectory(at: duplicateDirectory, withIntermediateDirectories: true)
let duplicateFile = duplicateDirectory.appendingPathComponent("message-edit-history-v1.json")
let duplicateData = try JSONEncoder().encode([edit("same", 1, "one"), edit("same", 1, "different")])
try duplicateData.write(to: duplicateFile)
let duplicateJournal = LocalEditHistoryJournal()
duplicateJournal.start(in: duplicateDirectory)
if case .success = duplicateJournal.backupSnapshot(account: 1) { fatalError("duplicate ids must not be silently dropped") }
let preservedDuplicateData = try Data(contentsOf: duplicateFile)
precondition(preservedDuplicateData == duplicateData)
print("local edit history backup tests passed")
