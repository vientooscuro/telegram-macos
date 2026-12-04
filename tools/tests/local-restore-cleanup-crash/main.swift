import Darwin
import Foundation
import TelegramCore

installSyntheticLegacyParser()

func check(_ condition: @autoclosure () throws -> Bool) throws { if try !condition() { fatalError("check failed") } }
let mode = CommandLine.arguments[1]
let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let target = root.appendingPathComponent("target", isDirectory: true)
let media = root.appendingPathComponent("media", isDirectory: true)
let input = root.appendingPathComponent("input.json")
if mode == "quarantine-crash" {
    let childTarget = open(target.path, O_RDONLY | O_DIRECTORY)
    let childStage = open(root.appendingPathComponent("quarantine-test").path, O_RDONLY | O_DIRECTORY)
    let name = CommandLine.arguments[3]
    guard renameatx_np(childTarget, name, childStage, "quarantine-" + name, UInt32(RENAME_EXCL)) == 0 else { _exit(1) }
    _exit(44)
}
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
let quarantineStage = root.appendingPathComponent("quarantine-test")
try FileManager.default.createDirectory(at: quarantineStage, withIntermediateDirectories: false)
let stageFD = open(quarantineStage.path, O_RDONLY | O_DIRECTORY)
let targetFD = open(target.path, O_RDONLY | O_DIRECTORY)
defer { close(stageFD); close(targetFD) }
let name = "restore-\(UUID().uuidString).jpg"
let isolated = "quarantine-" + name
let foreign = Data("foreign file".utf8)
try foreign.write(to: target.appendingPathComponent(name))
let child = Process()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = ["quarantine-crash", root.path, name]
try child.run()
child.waitUntilExit()
try check(child.terminationStatus == 44)
try check(!LocalMessageRestoreStage.reconcileTarget(stageFD: stageFD, targetFD: targetFD, targetName: name, expected: "0:0", content: "0"))
try check(Data(contentsOf: target.appendingPathComponent(name)) == foreign)
try check(renameatx_np(targetFD, name, stageFD, isolated, UInt32(RENAME_EXCL)) == 0)
let replacement = Data("replacement file".utf8)
try replacement.write(to: target.appendingPathComponent(name))
try check(!LocalMessageRestoreStage.reconcileTarget(stageFD: stageFD, targetFD: targetFD, targetName: name, expected: "0:0", content: "0"))
try check(Data(contentsOf: quarantineStage.appendingPathComponent(isolated)) == foreign)
try check(Data(contentsOf: target.appendingPathComponent(name)) == replacement)
let raceName = "restore-\(UUID().uuidString).jpg"
let original = Data("original".utf8)
try original.write(to: target.appendingPathComponent(raceName))
let originalFD = openat(targetFD, raceName, O_RDONLY)
var originalInfo = stat()
try check(fstat(originalFD, &originalInfo) == 0)
close(originalFD)
let originalID = "\(originalInfo.st_dev):\(originalInfo.st_ino)"
let originalContent = "\(originalInfo.st_size):\(originalInfo.st_mtimespec.tv_sec):\(originalInfo.st_mtimespec.tv_nsec)"
LocalMessageRestoreStage.quarantineBeforeRename = {
    precondition(renameat(targetFD, raceName, stageFD, "held-original") == 0)
    try! foreign.write(to: target.appendingPathComponent(raceName))
}
try check(!LocalMessageRestoreStage.reconcileTarget(stageFD: stageFD, targetFD: targetFD, targetName: raceName, expected: originalID, content: originalContent))
LocalMessageRestoreStage.quarantineBeforeRename = nil
try check(Data(contentsOf: target.appendingPathComponent(raceName)) == foreign)
try check(Data(contentsOf: quarantineStage.appendingPathComponent("held-original")) == original)
for phase in 0..<5 {
    let stage = root.appendingPathComponent("message-restore-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    if phase == 1 { try Data("part".utf8).write(to: stage.appendingPathComponent("stage.owner.pending")) }
    if phase >= 2 { try Data(stage.lastPathComponent.utf8).write(to: stage.appendingPathComponent("stage.owner")) }
    if phase >= 3 { try Data("partial database".utf8).write(to: stage.appendingPathComponent("stage.sqlite3")) }
    if phase >= 4 { try Data("part".utf8).write(to: stage.appendingPathComponent("stage.ready.pending")) }
    try check(LocalMessageRestoreRecovery.recover(stageDirectory: stage, stagingRoot: root, targetDirectory: target, deleted: journal) == .discarded)
    try check(!FileManager.default.fileExists(atPath: stage.path))
}
let unknownStage = root.appendingPathComponent("message-restore-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: unknownStage, withIntermediateDirectories: false)
try Data(unknownStage.lastPathComponent.utf8).write(to: unknownStage.appendingPathComponent("stage.owner"))
try foreign.write(to: unknownStage.appendingPathComponent("unexpected"))
try check(LocalMessageRestoreRecovery.recover(stageDirectory: unknownStage, stagingRoot: root, targetDirectory: target, deleted: journal) == .conflict)
try check(Data(contentsOf: unknownStage.appendingPathComponent("unexpected")) == foreign)
let inputForRace = root.appendingPathComponent("race-input.json")
try Data("[]".utf8).write(to: inputForRace)
let sourceForRace = try FileHandle(forReadingFrom: inputForRace)
let recoveryStarted = DispatchSemaphore(value: 0)
let recoveryFinished = DispatchSemaphore(value: 0)
var sawBusy = false
LocalMessageRestoreStage.beforeStageLock = { stage in
    DispatchQueue.global().async {
        recoveryStarted.signal()
        do {
            _ = try LocalMessageRestoreRecovery.recover(stageDirectory: stage, stagingRoot: root, targetDirectory: target, deleted: journal)
        } catch LocalMessageRestoreStage.Failure.busy {
            sawBusy = true
        } catch {}
        recoveryFinished.signal()
    }
    precondition(recoveryStarted.wait(timeout: .now() + 5) == .success)
    precondition(recoveryFinished.wait(timeout: .now() + 0.1) == .timedOut)
}
let activeStage = try LocalMessageRestoreStage(directory: root, account: 1, source: sourceForRace)
LocalMessageRestoreStage.beforeStageLock = nil
try check(recoveryFinished.wait(timeout: .now() + 5) == .success && sawBusy)
try check(FileManager.default.fileExists(atPath: activeStage.directory.path))
print("restore interrupted copy recovery tests passed")
