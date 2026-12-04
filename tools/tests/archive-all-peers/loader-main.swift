import Foundation
let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let scope = ArchiveAllPeersScope(profile: "test", accountRecord: -2, user: 9, sourceIdentity: Data(repeating: 1, count: 32))
let storage = try ArchiveAllPeersFileStorage(basePath: base, scope: scope)
let checkpoint = ArchiveAllPeersCheckpoint(scope: scope, cursor: "cursor", generation: 3, scanning: true, pending: [], retained: [], confirmed: [10])
let bytes = try storage.compareAndSave(expected: nil, next: checkpoint)
let wireScope = DocumentArchivePeersScope(profile: scope.profile, accountRecord: scope.accountRecord, user: scope.user, sourceIdentity: scope.sourceIdentity)
let value = DocumentArchivePeersCheckpoint(scope: wireScope, cursor: checkpoint.cursor, generation: 3, scanning: true, pending: [], retained: [], confirmed: [10])
let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
var callback: ((DocumentArchivePeersCheckpoint?) -> Void)?
var loadError: Error?
let operation = DocumentCancellation()
let cancellation = ArchiveAllPeersLoader.load(scope: scope, storage: storage, parse: { _, done in
    callback = done; started.signal(); return operation
}, completion: { result in
    if case let .failure(error) = result { loadError = error }
    finish.signal()
})
precondition(started.wait(timeout: .now() + 5) == .success)
var changed = checkpoint; changed.confirmed.append(11)
try storage.compareAndSave(expected: bytes, next: changed)
callback?(value)
precondition(finish.wait(timeout: .now() + 5) == .success)
precondition(loadError is ArchiveAllPeersStorageError)
let started2 = DispatchSemaphore(value: 0), finish2 = DispatchSemaphore(value: 0)
var callback2: ((DocumentArchivePeersCheckpoint?) -> Void)?
let op2 = DocumentCancellation()
let cancel2 = ArchiveAllPeersLoader.load(scope: scope, storage: storage, parse: { _, done in
    callback2 = done; started2.signal(); return op2
}, completion: { _ in finish2.signal() })
precondition(started2.wait(timeout: .now() + 5) == .success)
cancel2.cancel()
callback2?(value)
precondition(finish2.wait(timeout: .now() + 0.1) == .timedOut)
precondition(op2.isCancelled)
let persisted = try storage.load()!
let failing = try ArchiveAllPeersFileStorage(basePath: base, scope: scope, fault: { stage in
    if stage == .afterRename { throw NSError(domain: "fixture", code: 1) }
})
let staleQueue = try ArchiveAllPeersQueue(scope: scope, storage: failing, saved: changed, bytes: persisted)
do { try staleQueue.restartRetainingRetry(); preconditionFailure() }
catch ArchiveAllPeersStorageError.outcomeUncertain {} catch { preconditionFailure() }
precondition(!staleQueue.isValid && !staleQueue.isComplete)
do { try staleQueue.acknowledge(generation: changed.generation, peerIds: [10]); preconditionFailure() }
catch ArchiveAllPeersError.invalidated {} catch { preconditionFailure() }
let recoveredBytes = try storage.load()!
let recovered = try JSONDecoder().decode(ArchiveAllPeersCheckpoint.self, from: recoveredBytes)
precondition(recovered.generation == changed.generation + 1)
withExtendedLifetime(cancellation) {}
print("archive loader checks passed")
