import Darwin
import Foundation
import TelegramCore

installSyntheticLegacyParser()

func check(_ condition: @autoclosure () throws -> Bool) throws { if try !condition() { fatalError("check failed") } }

let args = CommandLine.arguments
let mode = args[1]
let root = URL(fileURLWithPath: args[2], isDirectory: true)
let sourceURL = root.appendingPathComponent("input.json")
let deleted = LocalDeletedMessagesJournal()
let edits = LocalEditHistoryJournal()
if mode == "before" {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("[{}]".utf8).write(to: sourceURL)
}
deleted.start(in: root)
edits.start(in: root)
if mode == "before" {
    deleted.append(.init(id: "before-deleted", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "old"))
    edits.append(.init(id: "before-edit", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "old", kind: .edited))
    deleted.append(.init(id: "other", accountPeerId: 2, peerId: 1, messageId: 1, date: 1, text: "other"))
}
try check(deleted.flush() && edits.flush())
let source = try FileHandle(forReadingFrom: sourceURL)
defer { source.closeFile() }
let stage: LocalMessageRestoreStage
if mode == "before" {
    stage = try LocalMessageRestoreStage(directory: root, account: 1, source: source)
    _ = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "after-deleted", accountPeerId: 1, peerId: 1, messageId: 2, date: 2, text: "new"), .init(id: "after-edit", accountPeerId: 1, peerId: 1, messageId: 2, date: 2, text: "new", kind: .edited)]))
    _ = try stage.prepareAttachments(from: nil, to: root, isAllowed: { true })
} else {
    let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("message-restore-") }
    try check(directories.count == 1)
    stage = try LocalMessageRestoreStage(reopening: directories[0], source: source)
}
if mode == "before" {
    let checkpoint = try deleted.restoreCheckpoint(account: 1, edits: edits)
    var peers = 0
    _ = try deleted.applyRestoreRetainingStage(stage: stage, checkpoint: checkpoint, mode: .replace, edits: edits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in
        peers += 1
        if peers == 3 { _exit(42) }
        return true
    }, isAllowed: { true })
    fatalError("crash injection did not run")
} else if mode == "after" {
    try check(try deleted.records(account: 1, peer: 1).get().map(\.id) == ["before-deleted"])
    try check(edits.edits(account: 1, peer: 1, namespace: 0, message: 1).map(\.id) == ["before-edit"])
    try check(!(try deleted.wasRestoreApplied(session: stage.directory.lastPathComponent, account: 1).get()))
    let checkpoint = try deleted.restoreCheckpoint(account: 1, edits: edits)
    try check(try deleted.applyRestoreRetainingStage(stage: stage, checkpoint: checkpoint, mode: .replace, edits: edits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true }) == .applied)
    _exit(43)
} else {
    try check(try deleted.records(account: 1, peer: 1).get().map(\.id) == ["after-deleted"])
    try check(edits.edits(account: 1, peer: 1, namespace: 0, message: 2).map(\.id) == ["after-edit"])
    try check(try deleted.records(account: 2, peer: 1).get().map(\.id) == ["other"])
    try check(try deleted.wasRestoreApplied(session: stage.directory.lastPathComponent, account: 1).get())
    print("restore crash recovery tests passed")
}
