import Darwin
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
let manyPeersStage = try LocalMessageRestoreStage(directory: root, account: 1, source: handle)
for page in 0..<40 {
    let records = (0..<256).compactMap { index -> MessageSavingRecord? in
        let peer = page * 256 + index
        guard peer <= 10_000 else { return nil }
        return .init(id: "peer-\(peer)", accountPeerId: 1, peerId: Int64(peer), messageId: 1, date: 1, text: "test")
    }
    let end: Int64 = page == 39 ? 100 : Int64(page + 1)
    _ = try manyPeersStage.append(.init(identity: manyPeersStage.sourceIdentity, fromOffset: Int64(page), nextOffset: end, fromState: page == 0 ? .start : .afterRecord, nextState: page == 39 ? .trailing : .afterRecord, complete: page == 39, records: records))
}
var peerCursor: Int64?
var peerCount = 0
while true {
    let batch = try manyPeersStage.selectedPeers(after: peerCursor, limit: 256)
    if batch.isEmpty { break }
    precondition(batch.count <= 256 && (peerCursor == nil || batch[0] > peerCursor!))
    peerCount += batch.count
    peerCursor = batch.last
}
precondition(peerCount == 10_001)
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
let sourceAttachments = root.appendingPathComponent("source-attachments", isDirectory: true)
let targetAttachments = root.appendingPathComponent("target-attachments", isDirectory: true)
try FileManager.default.createDirectory(at: sourceAttachments, withIntermediateDirectories: false)
try FileManager.default.createDirectory(at: targetAttachments, withIntermediateDirectories: false)
try Data("source photo".utf8).write(to: sourceAttachments.appendingPathComponent("photo.jpg"))
try Data("existing photo".utf8).write(to: targetAttachments.appendingPathComponent("photo.jpg"))
let prepared = try stage.prepareAttachments(from: sourceAttachments, to: targetAttachments, isAllowed: { true })
precondition(prepared == 1 && stage.attachmentsReady)
let targetFiles = try FileManager.default.contentsOfDirectory(atPath: targetAttachments.path)
precondition(targetFiles.count == 2 && targetFiles.contains("photo.jpg"))
let originalTarget = try Data(contentsOf: targetAttachments.appendingPathComponent("photo.jpg"))
precondition(originalTarget == Data("existing photo".utf8))
let preparedName = targetFiles.first { $0 != "photo.jpg" }!
let preparedBytes = try Data(contentsOf: targetAttachments.appendingPathComponent(preparedName))
precondition(preparedBytes == Data("source photo".utf8))
let repeatedPreparation = try stage.prepareAttachments(from: sourceAttachments, to: targetAttachments, isAllowed: { true })
precondition(repeatedPreparation == 1)
let capacityStage = try LocalMessageRestoreStage(directory: root, account: 1, source: handle)
_ = try capacityStage.append(.init(identity: capacityStage.sourceIdentity, fromOffset: 0, nextOffset: 100, fromState: .start, nextState: .trailing, complete: true, records: [edited]))
do {
    _ = try capacityStage.prepareAttachments(from: sourceAttachments, to: targetAttachments, limits: .init(maximumFileBytes: 2, maximumTotalBytes: 1024, minimumFreeBytes: 0), isAllowed: { true })
    fatalError("oversized attachment accepted")
} catch LocalMessageRestoreStage.Failure.capacity {}
precondition(!capacityStage.attachmentsReady)
let afterCapacity = try FileManager.default.contentsOfDirectory(atPath: targetAttachments.path)
precondition(afterCapacity.count == 2)
do {
    _ = try capacityStage.prepareAttachments(from: sourceAttachments, to: targetAttachments, limits: .init(maximumFileBytes: 1024, maximumTotalBytes: 2, minimumFreeBytes: 0), isAllowed: { true })
    fatalError("total attachment limit ignored")
} catch LocalMessageRestoreStage.Failure.capacity {}
do {
    _ = try capacityStage.prepareAttachments(from: sourceAttachments, to: targetAttachments, limits: .init(maximumFileBytes: 1024, maximumTotalBytes: 1024, minimumFreeBytes: Int64.max), isAllowed: { true })
    fatalError("free space reserve ignored")
} catch LocalMessageRestoreStage.Failure.capacity {}
var recoveryDB: OpaquePointer?
precondition(sqlite3_open(capacityStage.directory.appendingPathComponent("stage.sqlite3").path, &recoveryDB) == SQLITE_OK)
var mapping: OpaquePointer?
precondition(sqlite3_prepare_v2(recoveryDB, "select target_name, temp_name from stage_attachments", -1, &mapping, nil) == SQLITE_OK)
precondition(sqlite3_step(mapping) == SQLITE_ROW)
let interruptedTarget = String(cString: sqlite3_column_text(mapping, 0))
let interruptedTemp = String(cString: sqlite3_column_text(mapping, 1))
sqlite3_finalize(mapping)
let tempURL = capacityStage.directory.appendingPathComponent(interruptedTemp)
try Data("partial from crash".utf8).write(to: tempURL)
try FileManager.default.linkItem(at: tempURL, to: targetAttachments.appendingPathComponent(interruptedTarget))
var interruptedInfo = stat()
precondition(lstat(tempURL.path, &interruptedInfo) == 0)
let interruptedIdentity = "\(interruptedInfo.st_dev):\(interruptedInfo.st_ino)"
let interruptedContent = "\(interruptedInfo.st_size):\(interruptedInfo.st_mtimespec.tv_sec):\(interruptedInfo.st_mtimespec.tv_nsec)"
var updateMapping: OpaquePointer?
precondition(sqlite3_prepare_v2(recoveryDB, "update stage_attachments set staged = 1, temp_identity = ?, temp_content_stamp = ?", -1, &updateMapping, nil) == SQLITE_OK)
let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
precondition(sqlite3_bind_text(updateMapping, 1, interruptedIdentity, -1, transient) == SQLITE_OK && sqlite3_bind_text(updateMapping, 2, interruptedContent, -1, transient) == SQLITE_OK && sqlite3_step(updateMapping) == SQLITE_DONE)
sqlite3_finalize(updateMapping)
precondition(sqlite3_close(recoveryDB) == SQLITE_OK)
let resumedPreparation = try capacityStage.prepareAttachments(from: sourceAttachments, to: targetAttachments, limits: .init(maximumFileBytes: 1024, maximumTotalBytes: 1024, minimumFreeBytes: 0), isAllowed: { true })
precondition(resumedPreparation == 1)
let repaired = try Data(contentsOf: targetAttachments.appendingPathComponent(interruptedTarget))
precondition(repaired == Data("source photo".utf8))
try stage.validatePrepared(isAllowed: { true })
try Data("changed copy".utf8).write(to: targetAttachments.appendingPathComponent(preparedName), options: .atomic)
do {
    try stage.validatePrepared(isAllowed: { true })
    fatalError("changed prepared attachment accepted")
} catch LocalMessageRestoreStage.Failure.sourceChanged {}
try FileManager.default.removeItem(at: sourceAttachments.appendingPathComponent("photo.jpg"))
try FileManager.default.createSymbolicLink(at: sourceAttachments.appendingPathComponent("photo.jpg"), withDestinationURL: input)
do {
    _ = try stage.prepareAttachments(from: sourceAttachments, to: targetAttachments, isAllowed: { true })
    fatalError("symlink attachment accepted")
} catch LocalMessageRestoreStage.Failure.attachmentUnavailable {}
precondition(!stage.attachmentsReady)
let unchangedTarget = try Data(contentsOf: targetAttachments.appendingPathComponent("photo.jpg"))
precondition(unchangedTarget == Data("existing photo".utf8))
let resumeInput = root.appendingPathComponent("resume.json")
try Data(repeating: 32, count: 100).write(to: resumeInput)
let resumeHandle = try FileHandle(forReadingFrom: resumeInput)
defer { resumeHandle.closeFile() }
var interrupted: LocalMessageRestoreStage? = try LocalMessageRestoreStage(directory: root, account: 1, source: resumeHandle)
let interruptedDirectory = interrupted!.directory
_ = try interrupted!.append(.init(identity: interrupted!.sourceIdentity, fromOffset: 0, nextOffset: 50, fromState: .start, nextState: .afterRecord, complete: false, records: [selected]))
interrupted = nil
let resumed = try LocalMessageRestoreStage(reopening: interruptedDirectory, source: resumeHandle)
let progress = try resumed.progress(source: resumeHandle)
precondition(progress.offset == 50 && progress.continuation == .afterRecord && !progress.complete && progress.counts.selected == 1)
do {
    _ = try resumed.progress(source: handle)
    fatalError("different source accepted for resume")
} catch LocalMessageRestoreStage.Failure.sourceChanged {}
let resumedCounts = try resumed.append(.init(identity: resumed.sourceIdentity, fromOffset: 50, nextOffset: 100, fromState: .afterRecord, nextState: .trailing, complete: true, records: [edited]))
precondition(resumedCounts.selected == 2 && resumed.isComplete)
do {
    _ = try LocalMessageRestoreStage(reopening: interruptedDirectory, source: resumeHandle)
    fatalError("active stage reopened concurrently")
} catch LocalMessageRestoreStage.Failure.busy {}
try resumed.releaseForRecovery()
let competing = try LocalMessageRestoreStage(reopening: interruptedDirectory, source: resumeHandle)
precondition(competing.isComplete)
do {
    _ = try competing.append(.init(identity: competing.sourceIdentity, fromOffset: 50, nextOffset: 100, fromState: .afterRecord, nextState: .trailing, complete: true, records: []))
    fatalError("stale process accepted a repeated page")
} catch LocalMessageRestoreStage.Failure.alreadyComplete {}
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
