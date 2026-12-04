import Foundation
final class Store: ArchiveAllPeersStorage {
    var data: Data?
    func load() throws -> Data? { data }
    func compareAndSave(expected: Data?, next: ArchiveAllPeersCheckpoint) throws -> Data {
        guard data == expected else { throw NSError(domain: "cas", code: 1) }
        let value = try JSONEncoder().encode(next); data = value; return value
    }
}
final class Spool: ArchiveAllPeersSpoolOperations {
    var ready: [Int64] = []
    var delayed: [Int64] = []
    func enqueue(_ peers: [Int64]) throws { for peer in peers where !ready.contains(peer) && !delayed.contains(peer) { ready.append(peer) } }
    func deferPeer(_ peer: Int64) throws { ready.removeAll { $0 == peer }; delayed.append(peer) }
    func remove(_ peer: Int64) throws { ready.removeAll { $0 == peer } }
    func rearm() throws { ready += delayed; delayed.removeAll() }
    func next(_ completion: @escaping (ArchiveAllPeersCoordinator.SpoolResult) -> Void) -> ArchiveAllPeersCoordinator.Cancel {
        if let peer = ready.first { completion(.peer(peer)) }
        else { completion(delayed.isEmpty ? .empty : .waiting) }
        return {}
    }
}
func wait(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(20)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.001)) }
    precondition(condition())
}
let scope = ArchiveAllPeersScope(profile: "synthetic", accountRecord: 1, user: 2, sourceIdentity: Data(repeating: 1, count: 32))
let store = Store(), spool = Spool()
let queue = try ArchiveAllPeersQueue(scope: scope, storage: store, saved: nil, bytes: nil)
var pages = 0, restored = 0, available = false, finished = false
var authorized = true
var previousCallback: ((ArchiveAllPeersCoordinator.PageResult) -> Void)?
let coordinator = ArchiveAllPeersCoordinator(queue: queue, spool: spool, authorized: { authorized }, fetch: { _, _, limit, _, done in
    previousCallback = done
    let start = pages * 100 + 1
    let end = min(start + min(limit, 100) - 1, 1101)
    pages += 1
    done(.page(peerIds: Array(start...end).map(Int64.init), deferred: [], nextCursor: end < 1101 ? "c\(end)" : nil))
    return {}
}, retry: { _, done in done(.unavailable); return {} }, restore: { _, done in
    if available { restored += 1 }
    done(available)
    return {}
}, finished: { finished = true })
coordinator.start()
wait { spool.delayed.count == 1101 }
precondition(pages == 12 && !finished && queue.checkpoint.confirmed.isEmpty)
available = true
coordinator.start()
wait { finished }
precondition(restored == 1101 && spool.ready.isEmpty && spool.delayed.isEmpty)
coordinator.stop()
previousCallback?(.page(peerIds: [9999], deferred: [], nextCursor: nil))
precondition(!spool.ready.contains(9999))
let isolatedStore = Store(), isolatedSpool = Spool()
let isolatedQueue = try ArchiveAllPeersQueue(scope: scope, storage: isolatedStore, saved: nil, bytes: nil)
var outstanding: ((ArchiveAllPeersCoordinator.PageResult) -> Void)?
var wasCancelled = false
let isolated = ArchiveAllPeersCoordinator(queue: isolatedQueue, spool: isolatedSpool, authorized: { authorized }, fetch: { _, _, _, _, done in
    outstanding = done; return { wasCancelled = true }
}, retry: { _, _ in {} }, restore: { _, _ in {} }, finished: { preconditionFailure() })
isolated.start()
wait { outstanding != nil }
authorized = false
outstanding?(.page(peerIds: [17], deferred: [], nextCursor: nil))
precondition(wasCancelled && isolatedSpool.ready.isEmpty && isolatedQueue.checkpoint.scanning)
authorized = true
isolated.start()
wait { outstanding != nil }
isolated.stop()
outstanding?(.page(peerIds: [18], deferred: [], nextCursor: nil))
precondition(isolatedSpool.ready.isEmpty && isolatedQueue.checkpoint.scanning)
let gatedStore = Store(), gatedSpool = Spool()
let saved = ArchiveAllPeersCheckpoint(scope: scope, cursor: nil, generation: 0, scanning: false, pending: [], retained: [], confirmed: [])
let savedBytes = try gatedStore.compareAndSave(expected: nil, next: saved)
let gatedQueue = try ArchiveAllPeersQueue(scope: scope, storage: gatedStore, saved: saved, bytes: savedBytes)
try gatedSpool.enqueue([44])
var jobs: [() -> Void] = []
let gated = ArchiveAllPeersCoordinator(queue: gatedQueue, spool: gatedSpool, authorized: { true }, fetch: { _, _, _, _, _ in {} },
    retry: { _, _ in {} }, restore: { _, done in done(true); return {} }, finished: {}, worker: { jobs.append($0) })
gated.start()
precondition(jobs.count == 1)
DispatchQueue.global().async(execute: jobs.removeFirst())
wait { !jobs.isEmpty }
let oldRemoval = jobs.removeFirst()
gated.stop()
let newerQueue = try ArchiveAllPeersQueue(scope: scope, storage: gatedStore, saved: saved, bytes: savedBytes)
try newerQueue.restartRetainingRetry()
try gatedSpool.enqueue([44])
try newerQueue.applyPage(generation: 1, expectedCursor: nil, peerIds: [], deferred: [], nextCursor: "newcursor")
var oldFinished = false
DispatchQueue.global().async { oldRemoval(); DispatchQueue.main.async { oldFinished = true } }
wait { oldFinished }
precondition(gatedSpool.ready == [44] && newerQueue.checkpoint.cursor == "newcursor")
print("archive coordinator checks passed")
