import Foundation
import Darwin
let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let scope = ArchiveAllPeersScope(profile: "fixture", accountRecord: -5, user: 10, sourceIdentity: Data(repeating: 4, count: 32))
let storage = try ArchiveAllPeersFileStorage(basePath: base, scope: scope)
let spool = ArchiveAllPeersSpool(storage: storage)
for start in stride(from: 1, through: 1101, by: 100) {
    try spool.enqueue(Array(start...min(start + 99, 1101)).map(Int64.init))
}
var delayed = 0
while true {
    let names = try spool.readyNames()
    if names.isEmpty { break }
    for name in names {
        let peer = Int64(bitPattern: UInt64(name, radix: 16)!)
        try spool.deferPeer(peer)
        delayed += 1
    }
}
let hasDelayed = try spool.hasDelayed()
precondition(delayed == 1101 && hasDelayed)
while try spool.rearm() {}
var restored = 0
while true {
    let names = try spool.readyNames()
    if names.isEmpty { break }
    for name in names {
        let peer = Int64(bitPattern: UInt64(name, radix: 16)!)
        try spool.remove(peer)
        restored += 1
    }
}
let stillDelayed = try spool.hasDelayed()
precondition(restored == 1101 && !stillDelayed)
let crashBase = base.appendingPathComponent("crash")
try FileManager.default.createDirectory(at: crashBase, withIntermediateDirectories: true)
let crashStorage = try ArchiveAllPeersFileStorage(basePath: crashBase, scope: scope)
let crashSpool = ArchiveAllPeersSpool(storage: crashStorage)
try crashSpool.enqueue([42])
let beforeCheckpoint = try crashStorage.load()
precondition(beforeCheckpoint == nil)
let afterRestart = ArchiveAllPeersSpool(storage: try ArchiveAllPeersFileStorage(basePath: crashBase, scope: scope))
try afterRestart.enqueue([42])
let firstNames = try afterRestart.readyNames()
precondition(firstNames.count == 1)
let queue = try ArchiveAllPeersQueue(scope: scope, storage: crashStorage, saved: nil, bytes: nil)
try queue.applyPage(generation: 0, expectedCursor: nil, peerIds: [], deferred: [], nextCursor: nil)
let checkpointBytes = try crashStorage.load()!
let saved = try JSONDecoder().decode(ArchiveAllPeersCheckpoint.self, from: checkpointBytes)
let recoveredQueue = try ArchiveAllPeersQueue(scope: scope, storage: crashStorage, saved: saved, bytes: checkpointBytes)
precondition(recoveredQueue.isComplete)
let stillPending = try afterRestart.readyNames()
precondition(stillPending.count == 1)
try afterRestart.remove(42)
let empty = try afterRestart.readyNames()
precondition(empty.isEmpty)
let other = ArchiveAllPeersScope(profile: "other", accountRecord: -5, user: 10, sourceIdentity: Data(repeating: 4, count: 32))
let otherSpool = ArchiveAllPeersSpool(storage: try ArchiveAllPeersFileStorage(basePath: crashBase, scope: other))
try afterRestart.enqueue([51])
let isolated = try otherSpool.readyNames()
precondition(isolated.isEmpty)
try afterRestart.enqueue([52])
let duplicateName = String(format: "%016llx", UInt64(52))
let duplicate = crashBase.appendingPathComponent("archive-all-peers").appendingPathComponent(crashStorage.name + ".delayed").appendingPathComponent(duplicateName)
let descriptor = open(duplicate.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
precondition(descriptor >= 0)
close(descriptor)
let hadDuplicate = try afterRestart.rearm()
precondition(hadDuplicate)
let recoveredNames = try afterRestart.readyNames()
precondition(recoveredNames.contains(duplicateName))
print("archive spool checks passed")
