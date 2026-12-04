import Foundation
import Darwin
import SQLite3
import TelegramCore

if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "legacy-durable-child" {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let scenario = CommandLine.arguments[3]
    if scenario == "unavailable" {
        LocalEditLegacyParser.install { _, _, _, _, completion in completion(nil); return {} }
    } else if scenario == "hanging" {
        LocalEditLegacyParser.install { _, _, _, _, _ in return {} }
    } else {
        installSyntheticLegacyParser()
    }
    let childJournal = LocalEditHistoryJournal()
    childJournal.start(in: root)
    childJournal.append(MessageSavingRecord(id: "new-durable", accountPeerId: 1, peerId: 42, messageId: 1, date: 10, text: "new", kind: .edited))
    childJournal.remove(id: "old-removed", account: 1, peer: 42, namespace: 0, message: 1)
    _ = childJournal.flush()
    _exit(42)
}

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "legacy-crash-child" {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    LocalEditLegacyParser.install { file, offset, expected, _, completion in
        if offset > 0 { _exit(42) }
        completion(syntheticLegacyPage(file: file, offset: offset, expected: expected))
        return {}
    }
    let crashJournal = LocalEditHistoryJournal()
    crashJournal.start(in: root)
    dispatchMain()
}

installSyntheticLegacyParser()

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
precondition(awaitLegacy(corrupt))
let recovered = try corrupt.backupSnapshot(account: 1).get()
precondition(recovered.records.map(\.id) == ["queued-edit"])
let largeDirectory = directory.appendingPathComponent("large")
try FileManager.default.createDirectory(at: largeDirectory, withIntermediateDirectories: true)
let original = (0..<5100).map { i in MessageSavingRecord(id: "history-\(i)", accountPeerId: i == 5099 ? 2 : 1, peerId: 42, messageId: 1, date: Int32(i), text: "version-\(i)", kind: .edited) }
try JSONEncoder().encode(original).write(to: largeDirectory.appendingPathComponent("message-edit-history-v1.json"))
let largeJournal = LocalEditHistoryJournal()
largeJournal.start(in: largeDirectory)
if case .success = largeJournal.backupSnapshot(account: 1) { fatalError("large snapshot must not allocate all records") }
precondition(awaitLegacy(largeJournal))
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
precondition(awaitLegacy(reopenedAgain))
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
precondition(awaitLegacy(conflictJournal))
let conflictChanged = try JSONEncoder().encode([edit("immutable-id", 1, "changed")])
try conflictChanged.write(to: conflictFile, options: .atomic)
precondition(!conflictJournal.flush())
let preservedConflict = try Data(contentsOf: conflictFile)
precondition(preservedConflict == conflictChanged)
try conflictOriginal.write(to: conflictFile, options: .atomic)
precondition(awaitLegacy(conflictJournal))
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
let heldDirectory = directory.appendingPathComponent("held")
try FileManager.default.createDirectory(at: heldDirectory, withIntermediateDirectories: true)
let heldURL = heldDirectory.appendingPathComponent("message-edit-history-v1.json")
let heldRecords = [edit("remove-during-migration", 1, "old"), edit("keep-during-migration", 1, "kept")]
try JSONEncoder().encode(heldRecords).write(to: heldURL)
let heldReady = DispatchSemaphore(value: 0)
var releaseHeld: (() -> Void)?
LocalEditLegacyParser.install { file, offset, expected, _, completion in
    let page = syntheticLegacyPage(file: file, offset: offset, expected: expected)
    releaseHeld = { completion(page) }
    heldReady.signal()
    return {}
}
let heldJournal = LocalEditHistoryJournal()
heldJournal.start(in: heldDirectory)
precondition(heldReady.wait(timeout: .now() + 5) == .success)
heldJournal.remove(id: "remove-during-migration", account: 1, peer: 42, namespace: 0, message: 1)
heldJournal.append(edit("new-during-migration", 1, "new"))
precondition(!heldJournal.flush())
installSyntheticLegacyParser()
releaseHeld?()
precondition(awaitLegacy(heldJournal))
let heldIDs = Set(heldJournal.edits(account: 1, peer: 42, namespace: 0, message: 1).map(\.id))
precondition(heldIDs == ["keep-during-migration", "new-during-migration"])

let partialDirectory = directory.appendingPathComponent("partial")
try FileManager.default.createDirectory(at: partialDirectory, withIntermediateDirectories: true)
let partialURL = partialDirectory.appendingPathComponent("message-edit-history-v1.json")
let partialRecords = (0..<200).map { edit("partial-\($0)", 1, "value-\($0)") }
let partialData = try JSONEncoder().encode(partialRecords)
try partialData.write(to: partialURL)
let partialFailed = DispatchSemaphore(value: 0)
LocalEditLegacyParser.install { file, offset, expected, _, completion in
    if offset == 0 { completion(syntheticLegacyPage(file: file, offset: offset, expected: expected)) }
    else { completion(nil); partialFailed.signal() }
    return {}
}
let partialJournal = LocalEditHistoryJournal()
partialJournal.start(in: partialDirectory)
precondition(partialFailed.wait(timeout: .now() + 5) == .success)
precondition(!partialJournal.flush())
var partialDB: OpaquePointer?
precondition(sqlite3_open(partialDirectory.appendingPathComponent("message-deleted-history-v2.sqlite3").path, &partialDB) == SQLITE_OK)
var partialQuery: OpaquePointer?
precondition(sqlite3_prepare_v2(partialDB, "select count(*) from edit_events", -1, &partialQuery, nil) == SQLITE_OK)
precondition(sqlite3_step(partialQuery) == SQLITE_ROW && sqlite3_column_int(partialQuery, 0) == 0)
sqlite3_finalize(partialQuery)
precondition(sqlite3_close(partialDB) == SQLITE_OK)
let retainedPartialData = try Data(contentsOf: partialURL)
precondition(retainedPartialData == partialData)
installSyntheticLegacyParser()
precondition(awaitLegacy(partialJournal))
precondition(partialJournal.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 200)

let changedDirectory = directory.appendingPathComponent("changing")
try FileManager.default.createDirectory(at: changedDirectory, withIntermediateDirectories: true)
let changedURL = changedDirectory.appendingPathComponent("message-edit-history-v1.json")
try JSONEncoder().encode([edit("stale", 1, "old")]).write(to: changedURL)
let changedReady = DispatchSemaphore(value: 0)
var releaseChanged: (() -> Void)?
LocalEditLegacyParser.install { file, offset, expected, _, completion in
    let page = syntheticLegacyPage(file: file, offset: offset, expected: expected)
    releaseChanged = { completion(page) }
    changedReady.signal()
    return {}
}
let changedJournal = LocalEditHistoryJournal()
changedJournal.start(in: changedDirectory)
precondition(changedReady.wait(timeout: .now() + 5) == .success)
try JSONEncoder().encode([edit("fresh", 1, "fresh")]).write(to: changedURL, options: .atomic)
installSyntheticLegacyParser()
releaseChanged?()
precondition(awaitLegacy(changedJournal))
precondition(changedJournal.edits(account: 1, peer: 42, namespace: 0, message: 1).map(\.id) == ["fresh"])
print("legacy migration concurrency tests passed")

let crashDirectory = directory.appendingPathComponent("legacy-crash")
try FileManager.default.createDirectory(at: crashDirectory, withIntermediateDirectories: true)
let crashFile = crashDirectory.appendingPathComponent("message-edit-history-v1.json")
let crashBytes = try JSONEncoder().encode((0..<200).map { edit("crash-\($0)", 1, "version-\($0)") })
try crashBytes.write(to: crashFile)
let process = Process()
process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
process.arguments = ["legacy-crash-child", crashDirectory.path]
try process.run()
process.waitUntilExit()
precondition(process.terminationStatus == 42)
let bytesAfterCrash = try Data(contentsOf: crashFile)
precondition(bytesAfterCrash == crashBytes)
let restartJournal = LocalEditHistoryJournal()
restartJournal.start(in: crashDirectory)
precondition(awaitLegacy(restartJournal))
precondition(restartJournal.edits(account: 1, peer: 42, namespace: 0, message: 1).count == 200)
print("legacy migration crash recovery passed")

for scenario in ["unavailable", "hanging", "damaged"] {
    let testDirectory = directory.appendingPathComponent("durable-\(scenario)")
    try FileManager.default.createDirectory(at: testDirectory, withIntermediateDirectories: true)
    let legacyFile = testDirectory.appendingPathComponent("message-edit-history-v1.json")
    let validLegacy = try JSONEncoder().encode([edit("old-removed", 1, "old")])
    try (scenario == "damaged" ? Data("invalid json".utf8) : validLegacy).write(to: legacyFile)
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["legacy-durable-child", testDirectory.path, scenario]
    try child.run()
    child.waitUntilExit()
    precondition(child.terminationStatus == 42)
    try validLegacy.write(to: legacyFile, options: .atomic)
    let journalAfterRestart = LocalEditHistoryJournal()
    journalAfterRestart.start(in: testDirectory)
    precondition(awaitLegacy(journalAfterRestart))
    let ids = journalAfterRestart.edits(account: 1, peer: 42, namespace: 0, message: 1).map(\.id)
    precondition(ids == ["new-durable"], "durable operations lost or tombstone resurrected: \(scenario)")
}
print("durable operations across XPC failure tests passed")
