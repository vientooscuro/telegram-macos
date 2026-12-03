import Darwin
import Foundation
import TelegramCore

func check(_ condition: @autoclosure () throws -> Bool) throws { if try !condition() { fatalError("check failed") } }
let mode = CommandLine.arguments[1]
let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let target = root.appendingPathComponent("target", isDirectory: true)
let media = root.appendingPathComponent("media", isDirectory: true)
let input = root.appendingPathComponent("input.json")
if mode == "before" {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    try Data("user data".utf8).write(to: target.appendingPathComponent("user.txt"))
    try Data("[{}]".utf8).write(to: input)
    try Data(repeating: 42, count: 1024 * 1024).write(to: media.appendingPathComponent("photo.jpg"))
    let source = try FileHandle(forReadingFrom: input)
    let stage = try LocalMessageRestoreStage(directory: root, account: 1, source: source)
    _ = try stage.append(.init(identity: stage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "media", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "photo", mediaPath: "photo.jpg")]))
    _ = try stage.prepareAttachments(from: media, to: target, limits: .init(maximumFileBytes: 2 * 1024 * 1024, maximumTotalBytes: 2 * 1024 * 1024, minimumFreeBytes: 0), isAllowed: {
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: stage.directory.path), entries.contains(where: { $0.hasPrefix("attachment-") }) { _exit(44) }
        return true
    })
    fatalError("copy crash injection did not run")
}
try FileManager.default.removeItem(at: input)
try FileManager.default.removeItem(at: media)
let journal = LocalDeletedMessagesJournal()
journal.start(in: root)
try check(journal.flush())
let stages = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("message-restore-") }
try check(stages.count == 1)
let result = try LocalMessageRestoreRecovery.recover(stageDirectory: stages[0], stagingRoot: root, targetDirectory: target, deleted: journal)
try check(result == .discarded)
try check(!FileManager.default.fileExists(atPath: stages[0].path))
let retained = try Data(contentsOf: target.appendingPathComponent("user.txt"))
try check(retained == Data("user data".utf8))
let files = try FileManager.default.contentsOfDirectory(atPath: target.path)
try check(files == ["user.txt"])
print("restore interrupted copy recovery tests passed")
