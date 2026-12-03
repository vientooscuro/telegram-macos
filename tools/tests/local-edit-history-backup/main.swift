import Foundation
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
print("local edit history backup tests passed")
