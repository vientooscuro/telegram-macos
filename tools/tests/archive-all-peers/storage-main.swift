import Foundation
import Darwin

let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let scope = ArchiveAllPeersScope(profile: "synthetic", accountRecord: -4, user: 12, sourceIdentity: Data(repeating: 3, count: 32))
if CommandLine.arguments.count > 2 {
    let writer = try ArchiveAllPeersFileStorage(basePath: base, scope: scope)
    let expected = ArchiveAllPeersCheckpoint(scope: scope, cursor: "cur", generation: 0, scanning: true, pending: [], retained: [], confirmed: [9, 10])
    var next = expected
    next.confirmed.append(Int64(CommandLine.arguments[2])!)
    do { try writer.compareAndSave(expected: expected, next: next); exit(0) }
    catch ArchiveAllPeersStorageError.conflict { exit(3) }
    catch { exit(4) }
}
let a = try ArchiveAllPeersFileStorage(basePath: base, scope: scope)
let b = try ArchiveAllPeersFileStorage(basePath: base, scope: scope)
let initial = try a.load()
precondition(initial == nil)
let first = ArchiveAllPeersCheckpoint(scope: scope, cursor: "cur", generation: 0, scanning: true, pending: [], retained: [], confirmed: [9])
try a.compareAndSave(expected: nil, next: first)
let loadedFirst = try b.load()
precondition(loadedFirst == first)
var second = first
second.confirmed.append(10)
try b.compareAndSave(expected: first, next: second)
do { try a.compareAndSave(expected: first, next: first); preconditionFailure() } catch {}
let loadedSecond = try a.load()
precondition(loadedSecond == second)
let childA = Process()
let childB = Process()
for (child, value) in [(childA, "20"), (childB, "21")] {
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [base.path, value]
    try child.run()
}
childA.waitUntilExit()
childB.waitUntilExit()
precondition(Set([childA.terminationStatus, childB.terminationStatus]) == Set([0, 3]))
let afterRace = try a.load()!
precondition(afterRace.confirmed.count == 3)
enum Injected: Error { case failure }
let beforeFailure = try ArchiveAllPeersFileStorage(basePath: base, scope: scope, fault: { stage in
    if stage == .beforeRename { throw Injected.failure }
})
var after = afterRace
after.confirmed.append(30)
do { try beforeFailure.compareAndSave(expected: afterRace, next: after); preconditionFailure() } catch {}
let beforeReload = try a.load()
precondition(beforeReload == afterRace)
let afterFailure = try ArchiveAllPeersFileStorage(basePath: base, scope: scope, fault: { stage in
    if stage == .afterRename { throw Injected.failure }
})
do {
    try afterFailure.compareAndSave(expected: afterRace, next: after)
    preconditionFailure()
} catch ArchiveAllPeersStorageError.outcomeUncertain {
} catch { preconditionFailure("unexpected error") }
let afterReload = try ArchiveAllPeersFileStorage(basePath: base, scope: scope).load()
precondition(afterReload == after)
do { try a.compareAndSave(expected: afterRace, next: after); preconditionFailure() } catch {}
let directory = base.appendingPathComponent("archive-all-peers")
let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
let checkpoint = entries.first { $0.pathExtension == "json" }!
try Data("unfinished".utf8).write(to: directory.appendingPathComponent(".abandoned.tmp"))
let afterOrphan = try a.load()
precondition(afterOrphan == after)
try Data("{partial".utf8).write(to: checkpoint)
do { _ = try a.load(); preconditionFailure() } catch {}
do { try a.compareAndSave(expected: nil, next: first); preconditionFailure() } catch {}
try Data(repeating: 0, count: 128 * 1024 + 1).write(to: checkpoint)
do { _ = try a.load(); preconditionFailure() } catch {}
try FileManager.default.removeItem(at: checkpoint)
try FileManager.default.createSymbolicLink(at: checkpoint, withDestinationURL: base.appendingPathComponent("elsewhere"))
do { _ = try a.load(); preconditionFailure() } catch {}
let other = ArchiveAllPeersScope(profile: "other", accountRecord: -4, user: 12, sourceIdentity: Data(repeating: 3, count: 32))
let separate = try ArchiveAllPeersFileStorage(basePath: base, scope: other)
let loadedOther = try separate.load()
precondition(loadedOther == nil)
do { try separate.compareAndSave(expected: nil, next: second); preconditionFailure() } catch {}
let otherSource = ArchiveAllPeersScope(profile: "synthetic", accountRecord: -4, user: 12, sourceIdentity: Data(repeating: 4, count: 32))
let separateSource = try ArchiveAllPeersFileStorage(basePath: base, scope: otherSource)
let sourceValue = try separateSource.load()
precondition(sourceValue == nil)
let otherBase = base.appendingPathComponent("other-base")
try FileManager.default.createDirectory(at: otherBase, withIntermediateDirectories: true)
let separateBase = try ArchiveAllPeersFileStorage(basePath: otherBase, scope: scope)
let baseValue = try separateBase.load()
precondition(baseValue == nil)
print("archive storage checks passed")
