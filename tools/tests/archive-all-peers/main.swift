import Foundation

final class Storage: ArchiveAllPeersStorage {
    var data: Data?
    var fail = false
    func load() throws -> Data? { data }
    func compareAndSave(expected: Data?, next: ArchiveAllPeersCheckpoint) throws -> Data {
        if fail || data != expected { throw TestError.failed }
        let encoded = try JSONEncoder().encode(next)
        data = encoded
        return encoded
    }
    func queue(_ scope: ArchiveAllPeersScope) throws -> ArchiveAllPeersQueue {
        let saved = try data.map { try JSONDecoder().decode(ArchiveAllPeersCheckpoint.self, from: $0) }
        return try ArchiveAllPeersQueue(scope: scope, storage: self, saved: saved, bytes: data)
    }
}
enum TestError: Error { case failed }
let scope = ArchiveAllPeersScope(profile: "test", accountRecord: -1, user: 2, sourceIdentity: Data(repeating: 7, count: 32))
let storage = Storage()
let queue = try storage.queue(scope)
let tokenA = String(repeating: "a", count: 34)
let tokenB = String(repeating: "b", count: 34)
try queue.applyPage(generation: 0, expectedCursor: nil, peerIds: [10], deferred: [tokenA], nextCursor: "cursor")
let stale = try storage.queue(scope)
storage.fail = true
do { try queue.applyPage(generation: 0, expectedCursor: "cursor", peerIds: [11], deferred: [tokenB], nextCursor: nil); preconditionFailure() } catch {}
precondition(!queue.isValid && !queue.isComplete && queue.checkpoint.cursor == "cursor")
storage.fail = false
do { try queue.restartRetainingRetry(); preconditionFailure() } catch ArchiveAllPeersError.invalidated {} catch { preconditionFailure() }
let resumed = try storage.queue(scope)
try resumed.restartRetainingRetry()
do { try stale.restartRetainingRetry(); preconditionFailure() } catch {}
precondition(!stale.isValid && !stale.isComplete)
do { try resumed.applyPage(generation: 0, expectedCursor: nil, peerIds: [99], deferred: [], nextCursor: nil); preconditionFailure() } catch {}
try resumed.applyPage(generation: 1, expectedCursor: nil, peerIds: [10, 12], deferred: [tokenB], nextCursor: "newcursor")
precondition(resumed.checkpoint.retained == [tokenA] && resumed.checkpoint.pending == [tokenB])
try resumed.applyPage(generation: 1, expectedCursor: "newcursor", peerIds: [], deferred: [], nextCursor: nil)
precondition(resumed.checkpoint.retained.isEmpty && !resumed.isComplete)
try resumed.resolveRetry(generation: 1, tokenB, peerId: 13)
try resumed.acknowledge(generation: 1, peerIds: [10, 12, 13])
precondition(resumed.isComplete)
let other = ArchiveAllPeersScope(profile: "other", accountRecord: -1, user: 2, sourceIdentity: Data(repeating: 7, count: 32))
do { _ = try storage.queue(other); preconditionFailure() } catch {}
print("archive all peers checks passed")
