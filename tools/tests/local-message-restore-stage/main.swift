import Foundation
import SQLite3
import TelegramCore

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: root) }
let input = root.appendingPathComponent("input.json")
try Data(repeating: 32, count: 100).write(to: input)
let handle = try FileHandle(forReadingFrom: input)
defer { handle.closeFile() }
let stage = try LocalMessageRestoreStage(directory: root, account: 1, source: handle)
let selected = MessageSavingRecord(id: "selected", accountPeerId: 1, peerId: 2, messageId: 3, date: 1, text: "visible")
let foreign = MessageSavingRecord(id: "foreign", accountPeerId: 2, peerId: 2, messageId: 3, date: 1, text: "other account")
let edited = MessageSavingRecord(id: "edited", accountPeerId: 1, peerId: 2, messageId: 3, date: 1, text: "old", kind: .edited, mediaPath: "photo.jpg")
let first = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 0, nextOffset: 33, fromState: .start, nextState: .afterRecord, complete: false, records: [selected, foreign, edited]))
precondition(first.selected == 2 && first.otherAccounts == 1 && !stage.isComplete)
do {
    _ = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 33, nextOffset: 66, fromState: .afterRecord, nextState: .afterRecord, complete: false, records: [.init(id: "partial", accountPeerId: 1, peerId: 2, messageId: 8, date: 1, text: "must roll back"), .init(id: "unsafe", accountPeerId: 1, peerId: 2, messageId: 4, date: 1, text: "unsafe", mediaPath: "../secret")]))
    fatalError("unsafe name accepted")
} catch LocalMessageRestoreStage.Failure.invalidRecord {}
let second = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 33, nextOffset: 66, fromState: .afterRecord, nextState: .afterRecord, complete: false, records: [.init(id: "partial", accountPeerId: 1, peerId: 2, messageId: 8, date: 1, text: "must roll back")]))
precondition(second.selected == 3 && second.otherAccounts == 1)
do {
    _ = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 66, nextOffset: 99, fromState: .afterRecord, nextState: .afterRecord, complete: false, records: [selected]))
    fatalError("duplicate accepted")
} catch LocalMessageRestoreStage.Failure.duplicateRecord {}
do {
    _ = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 67, nextOffset: 100, fromState: .afterRecord, nextState: .trailing, complete: true, records: []))
    fatalError("skipped byte accepted")
} catch LocalMessageRestoreStage.Failure.invalidPage {}
let final = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 66, nextOffset: 100, fromState: .afterRecord, nextState: .trailing, complete: true, records: []))
precondition(final.selected == 3 && final.otherAccounts == 1 && stage.isComplete)
do {
    _ = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 100, nextOffset: 100, fromState: .trailing, nextState: .trailing, complete: true, records: []))
    fatalError("completed staging accepted another page")
} catch LocalMessageRestoreStage.Failure.alreadyComplete {}
var stageDatabase: OpaquePointer?
precondition(sqlite3_open_v2(stage.directory.appendingPathComponent("stage.sqlite3").path, &stageDatabase, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
var stageQuery: OpaquePointer?
precondition(sqlite3_prepare_v2(stageDatabase, "select count(*) from stage_records where account != 1", -1, &stageQuery, nil) == SQLITE_OK)
precondition(sqlite3_step(stageQuery) == SQLITE_ROW && sqlite3_column_int(stageQuery, 0) == 0)
sqlite3_finalize(stageQuery)
precondition(sqlite3_close(stageDatabase) == SQLITE_OK)
let changingInput = root.appendingPathComponent("changing.json")
try Data(repeating: 32, count: 100).write(to: changingInput)
let changingHandle = try FileHandle(forReadingFrom: changingInput)
defer { changingHandle.closeFile() }
let changing = try LocalMessageRestoreStage(directory: root, account: 1, source: changingHandle)
_ = try changing.append(.init(identity: changing.sourceIdentity, fromOffset: 0, nextOffset: 50, fromState: .start, nextState: .afterRecord, complete: false, records: [selected]))
try Data(repeating: 32, count: 101).write(to: changingInput)
do {
    _ = try changing.append(.init(identity: changing.sourceIdentity, fromOffset: 50, nextOffset: 100, fromState: .afterRecord, nextState: .trailing, complete: true, records: []))
    fatalError("changed source accepted")
} catch LocalMessageRestoreStage.Failure.sourceChanged {}
precondition(!changing.isComplete)
print("local message restore stage tests passed")
