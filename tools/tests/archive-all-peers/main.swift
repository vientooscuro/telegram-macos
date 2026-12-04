import Foundation

final class Storage: ArchiveAllPeersStorage {
    var data: Data?
    var checkpoint: ArchiveAllPeersCheckpoint? { try? load() }
    var fail = false
    func load() throws -> ArchiveAllPeersCheckpoint? {
        guard let data else { return nil }
        return try JSONDecoder().decode(ArchiveAllPeersCheckpoint.self, from: data)
    }
    func compareAndSave(expected: ArchiveAllPeersCheckpoint?, next: ArchiveAllPeersCheckpoint) throws {
        if fail || checkpoint != expected { throw TestError.failed }
        data = try JSONEncoder().encode(next)
    }
}
enum TestError: Error { case failed }
let scope = ArchiveAllPeersScope(profile: "test", accountRecord: 1, user: 2, sourceIdentity: Data(repeating: 7, count: 32))
let negativeRecord = ArchiveAllPeersScope(profile: "test", accountRecord: Int64.min, user: 2, sourceIdentity: Data(repeating: 7, count: 32))
precondition(negativeRecord.isValid)
let storage = Storage()
let queue = try ArchiveAllPeersQueue(scope: scope, storage: storage)
let tokenA = String(repeating: "a", count: 34)
let tokenB = String(repeating: "b", count: 34)
try queue.applyPage(generation: 0, expectedCursor: nil, peerIds: [10], deferred: [tokenA], nextCursor: "cursor")
precondition(queue.checkpoint.cursor == "cursor" && queue.checkpoint.pending == [tokenA])
storage.fail = true
do { try queue.applyPage(generation: 0, expectedCursor: "cursor", peerIds: [11], deferred: [tokenB], nextCursor: nil); preconditionFailure() } catch {}
precondition(queue.checkpoint.cursor == "cursor" && queue.checkpoint.confirmed == [10])
storage.fail = false
let resumed = try ArchiveAllPeersQueue(scope: scope, storage: storage)
precondition(resumed.checkpoint == queue.checkpoint)
try resumed.restartRetainingRetry()
precondition(resumed.checkpoint.cursor == nil && resumed.checkpoint.retained == [tokenA])
do { try resumed.applyPage(generation: 0, expectedCursor: nil, peerIds: [99], deferred: [], nextCursor: nil); preconditionFailure() } catch {}
precondition(resumed.checkpoint.retained == [tokenA] && resumed.checkpoint.scanning)
try resumed.applyPage(generation: resumed.checkpoint.generation, expectedCursor: nil, peerIds: [10, 12], deferred: [tokenB], nextCursor: "newcursor")
precondition(resumed.checkpoint.retained == [tokenA] && resumed.checkpoint.pending == [tokenB])
try resumed.applyPage(generation: resumed.checkpoint.generation, expectedCursor: "newcursor", peerIds: [], deferred: [], nextCursor: nil)
precondition(resumed.checkpoint.retained.isEmpty && resumed.checkpoint.pending == [tokenB])
precondition(!resumed.isComplete)
storage.fail = true
do { try resumed.resolveRetry(generation: resumed.checkpoint.generation, tokenB, peerId: 13); preconditionFailure() } catch {}
precondition(resumed.checkpoint.pending == [tokenB] && resumed.checkpoint.confirmed == [10, 12])
storage.fail = false
try resumed.resolveRetry(generation: resumed.checkpoint.generation, tokenB, peerId: 13)
precondition(resumed.checkpoint.confirmed == [10, 12, 13] && !resumed.isComplete)
try resumed.acknowledge(generation: resumed.checkpoint.generation, peerIds: [10, 12, 13])
precondition(resumed.isComplete)
let concurrent = try ArchiveAllPeersQueue(scope: scope, storage: storage)
try resumed.restartRetainingRetry()
do { try concurrent.restartRetainingRetry(); preconditionFailure() } catch {}
precondition(concurrent.isComplete && storage.checkpoint == resumed.checkpoint)
try resumed.applyPage(generation: resumed.checkpoint.generation, expectedCursor: nil, peerIds: [], deferred: [tokenA], nextCursor: "rescan")
try resumed.restartRetainingRetry()
try resumed.applyPage(generation: resumed.checkpoint.generation, expectedCursor: nil, peerIds: [], deferred: [tokenA], nextCursor: nil)
precondition(resumed.checkpoint.retained.isEmpty && resumed.checkpoint.pending == [tokenA])
let oversized = Array(1...101).map { String(format: "%034d", $0) }
let before = resumed.checkpoint
do { try resumed.restartRetainingRetry(); try resumed.applyPage(generation: resumed.checkpoint.generation, expectedCursor: nil, peerIds: [], deferred: oversized, nextCursor: nil); preconditionFailure() } catch {}
precondition(resumed.checkpoint.retained == before.pending && resumed.checkpoint.scanning)
let wrong = ArchiveAllPeersScope(profile: "other", accountRecord: 1, user: 2, sourceIdentity: Data(repeating: 7, count: 32))
do { _ = try ArchiveAllPeersQueue(scope: wrong, storage: storage); preconditionFailure() } catch {}
let badStore = Storage()
var malformed = resumed.checkpoint
malformed.pending = ["bad-token"]
badStore.data = try JSONEncoder().encode(malformed)
do { _ = try ArchiveAllPeersQueue(scope: scope, storage: badStore); preconditionFailure() } catch {}
print("archive all peers checks passed")
