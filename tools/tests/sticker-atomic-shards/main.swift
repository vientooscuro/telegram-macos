import Darwin
import Foundation

func readAll(_ snapshot: PanelStickerAtomicShards.Snapshot) -> [Data?] {
    (0..<PanelStickerAtomicShards.shardCount).map { try! snapshot.readShard($0) }
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "external" {
    let store = PanelStickerAtomicShards(root: URL(fileURLWithPath: arguments[2], isDirectory: true))
    let original = try store.open()
    _ = try store.publish(changes: [0: Data("external".utf8)], expected: original)
    exit(0)
}
if arguments.count == 3, arguments[1] == "crash" || arguments[1] == "crash-after" {
    let store = PanelStickerAtomicShards(root: URL(fileURLWithPath: arguments[2], isDirectory: true))
    let original = try store.open()
    if arguments[1] == "crash" {
        _ = try store.publish(changes: [0: Data("interrupted".utf8)], expected: original, beforePublication: { _exit(77) })
    } else {
        _ = try store.publish(changes: [0: Data("post-swap".utf8)], expected: original, afterPublicationBeforeSync: { _exit(77) })
    }
    exit(1)
}

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: directory) }
let store = PanelStickerAtomicShards(root: directory)
let absent = try store.open()
precondition(absent == nil)
let first = try store.publish(changes: [0: Data("a".utf8), 1: Data("b".utf8)], expected: nil)
precondition(readAll(first)[0] == Data("a".utf8) && readAll(first)[1] == Data("b".utf8))
let reopened = try store.open()!
precondition(readAll(reopened) == readAll(first))
let currentZero = directory.appendingPathComponent("current/00").path
var oldInfo = stat()
precondition(lstat(currentZero, &oldInfo) == 0)
let second = try store.publish(changes: [1: Data("new".utf8)], expected: first)
precondition(readAll(first)[1] == Data("b".utf8), "live reader lost the previous generation")
var newInfo = stat()
precondition(lstat(currentZero, &newInfo) == 0 && oldInfo.st_ino == newInfo.st_ino)
precondition(readAll(second)[0] == Data("a".utf8) && readAll(second)[1] == Data("new".utf8))
do {
    _ = try store.publish(changes: [0: Data("stale".utf8)], expected: reopened)
    fatalError("stale generation accepted")
} catch PanelStickerAtomicShardsError.conflict {}

let child = Process()
child.executableURL = URL(fileURLWithPath: arguments[0])
child.arguments = ["crash", directory.path]
try child.run()
child.waitUntilExit()
precondition(child.terminationStatus == 77)
let afterCrash = try store.open()!
precondition(readAll(afterCrash) == readAll(second), "partial generation became visible")

let afterSwapChild = Process()
afterSwapChild.executableURL = URL(fileURLWithPath: arguments[0])
afterSwapChild.arguments = ["crash-after", directory.path]
try afterSwapChild.run()
afterSwapChild.waitUntilExit()
precondition(afterSwapChild.terminationStatus == 77)
let afterSwapCrash = try store.open()!
precondition(readAll(afterSwapCrash)[0] == Data("post-swap".utf8))
let pending = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".pending-") }
precondition(pending.contains { (try? Data(contentsOf: $0.appendingPathComponent("00"))) == Data("a".utf8) }, "previous generation was removed before durability")

enum SyntheticFailure: Error { case sync }
do {
    _ = try store.publish(changes: [0: Data("sync-failure".utf8)], expected: afterSwapCrash, afterPublicationBeforeSync: { throw SyntheticFailure.sync })
    fatalError("simulated sync failure was accepted")
} catch PanelStickerAtomicShardsError.publishedButSyncFailed {}
let afterSyncFailure = try store.open()!
precondition(readAll(afterSyncFailure)[0] == Data("sync-failure".utf8))
let afterFailedPending = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".pending-") }
precondition(afterFailedPending.contains { (try? Data(contentsOf: $0.appendingPathComponent("00"))) == Data("post-swap".utf8) }, "sync failure removed previous generation")

let publishing = DispatchSemaphore(value: 0)
let publishRelease = DispatchSemaphore(value: 0)
let published = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    do {
        _ = try store.publish(changes: [0: Data("guarded".utf8)], expected: afterSyncFailure, beforePublication: {
            publishing.signal()
            publishRelease.wait()
        })
        published.signal()
    } catch { fatalError("guarded publication failed: \(error)") }
}
precondition(publishing.wait(timeout: .now() + 5) == .success)
do {
    _ = try store.open()
    fatalError("reader bypassed exclusive publication lock")
} catch PanelStickerAtomicShardsError.busy {}
publishRelease.signal()
precondition(published.wait(timeout: .now() + 5) == .success)

let a = try store.open()!
let b = try store.open()!
let group = DispatchGroup()
let counterQueue = DispatchQueue(label: "sticker-atomic-shards-results")
var successful = 0
var rejected = 0
for (snapshot, text) in [(a, "one"), (b, "two")] {
    group.enter()
    DispatchQueue.global().async {
        do {
            _ = try store.publish(changes: [0: Data(text.utf8)], expected: snapshot)
            counterQueue.sync { successful += 1 }
        } catch PanelStickerAtomicShardsError.busy {
            counterQueue.sync { rejected += 1 }
        } catch PanelStickerAtomicShardsError.conflict {
            counterQueue.sync { rejected += 1 }
        } catch {
            fatalError("unexpected publish error: \(error)")
        }
        group.leave()
    }
}
precondition(group.wait(timeout: .now() + 5) == .success)
precondition(successful == 1 && rejected == 1)
let concurrent = try store.open()!
precondition([Data("one".utf8), Data("two".utf8)].contains(readAll(concurrent)[0]!))
precondition(readAll(concurrent)[1] == Data("new".utf8))

let abandoned = directory.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false)
try Data([1]).write(to: abandoned.appendingPathComponent(".building"))
try Data("incomplete".utf8).write(to: abandoned.appendingPathComponent("00"))
let afterCleanup = try store.publish(changes: [1: Data("after-cleanup".utf8)], expected: concurrent)
precondition(!FileManager.default.fileExists(atPath: abandoned.path), "abandoned incomplete staging was not removed")
let preserved = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".pending-") }
if preserved.count < 8 {
    for _ in preserved.count..<8 {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true), withIntermediateDirectories: false)
    }
}
do {
    _ = try store.publish(changes: [0: Data("should-not-publish".utf8)], expected: afterCleanup)
    fatalError("unbounded recovery generations accepted")
} catch PanelStickerAtomicShardsError.recoveryRequired {}
let afterLimit = try store.open()!
precondition(readAll(afterLimit) == readAll(afterCleanup))

let shardOne = directory.appendingPathComponent("current/01").path
precondition(unlink(shardOne) == 0)
precondition(symlink("/etc/passwd", shardOne) == 0)
do {
    _ = try store.open()
    fatalError("symlink accepted")
} catch PanelStickerAtomicShardsError.io {}

let repairDirectory = directory.appendingPathComponent("repair", isDirectory: true)
try FileManager.default.createDirectory(at: repairDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let repairStore = PanelStickerAtomicShards(root: repairDirectory)
let intact = try repairStore.publish(changes: [0: Data("prior".utf8)], expected: nil)
let beforeExternal = try repairStore.hasChanged(since: intact)
precondition(!beforeExternal)
let brokenFile = repairDirectory.appendingPathComponent("current/00").path
precondition(unlink(brokenFile) == 0)
do { _ = try repairStore.open(); fatalError("missing shard was accepted") } catch PanelStickerAtomicShardsError.io {}
let brokenIdentity = try repairStore.currentIdentity()!
var replacement: [Int: Data] = [:]
for index in 0..<PanelStickerAtomicShards.shardCount { replacement[index] = Data() }
replacement[1] = Data("imported".utf8)
let repaired = try repairStore.publish(changes: replacement, expected: nil, replacingCorrupt: brokenIdentity)
let repairedData = try repaired.readShard(1)
let afterExternal = try repairStore.hasChanged(since: intact)
precondition(repairedData == Data("imported".utf8))
precondition(afterExternal)
let savedCorrupt = try FileManager.default.contentsOfDirectory(at: repairDirectory, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".pending-") }
precondition(savedCorrupt.count == 1, "corrupt generation was not preserved")
do {
    _ = try repairStore.publish(changes: replacement, expected: nil, replacingCorrupt: brokenIdentity)
    fatalError("stale corrupt identity accepted")
} catch PanelStickerAtomicShardsError.conflict {}

let externalDirectory = directory.appendingPathComponent("external", isDirectory: true)
try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let externalStore = PanelStickerAtomicShards(root: externalDirectory)
let externalOld = try externalStore.publish(changes: [0: Data("old".utf8)], expected: nil)
let external = Process()
external.executableURL = URL(fileURLWithPath: arguments[0])
external.arguments = ["external", externalDirectory.path]
try external.run()
external.waitUntilExit()
precondition(external.terminationStatus == 0)
let externalChanged = try externalStore.hasChanged(since: externalOld)
let oldData = try externalOld.readShard(0)
let externalNew = try externalStore.open()!
let newData = try externalNew.readShard(0)
precondition(externalChanged && oldData == Data("old".utf8) && newData == Data("external".utf8), "external publication was not detected safely")

let recoveryDirectory = directory.appendingPathComponent("recovery", isDirectory: true)
try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let recoveryStore = PanelStickerAtomicShards(root: recoveryDirectory)
let originalRecovery = try recoveryStore.publish(changes: [0: Data("known-good".utf8)], expected: nil)
do {
    _ = try recoveryStore.publish(changes: [0: Data("uncertain".utf8)], expected: originalRecovery, afterPublicationBeforeSync: { throw SyntheticFailure.sync })
    fatalError("uncertain publication was accepted")
} catch PanelStickerAtomicShardsError.publishedButSyncFailed {}
let candidates = try recoveryStore.recoveryNames()
precondition(candidates.count == 1)
let candidate = try recoveryStore.openRecovery(name: candidates[0])
let candidateData = try candidate.readShard(0)
precondition(candidateData == Data("known-good".utf8))
let uncertainIdentity = try recoveryStore.currentIdentity()!
let restored = try recoveryStore.publish(changes: [:], expected: nil, replacingCorrupt: uncertainIdentity, restoring: candidate)
let restoredData = try restored.readShard(0)
precondition(restoredData == Data("known-good".utf8))
let remainingRecovery = try recoveryStore.recoveryNames()
precondition(remainingRecovery.count == 2, "replaced generation was not retained")
do {
    _ = try recoveryStore.publish(changes: [:], expected: nil, replacingCorrupt: uncertainIdentity, restoring: candidate)
    fatalError("stale recovery identity accepted")
} catch PanelStickerAtomicShardsError.conflict {}

let permissionsDirectory = directory.appendingPathComponent("permissions", isDirectory: true)
try FileManager.default.createDirectory(at: permissionsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let permissionsStore = PanelStickerAtomicShards(root: permissionsDirectory)
_ = try permissionsStore.publish(changes: [0: Data("private".utf8)], expected: nil)
precondition(chmod(permissionsDirectory.path, 0o755) == 0)
do { _ = try permissionsStore.open(); fatalError("insecure directory was accepted") } catch PanelStickerAtomicShardsError.invalid {}
precondition(chmod(permissionsDirectory.path, 0o700) == 0)
let privateShard = permissionsDirectory.appendingPathComponent("current/00").path
precondition(chmod(privateShard, 0o644) == 0)
do { _ = try permissionsStore.open(); fatalError("insecure file was accepted") } catch PanelStickerAtomicShardsError.invalid {}
print("sticker atomic shards checks passed")
