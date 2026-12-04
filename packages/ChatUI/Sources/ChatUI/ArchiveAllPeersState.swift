import Foundation

struct ArchiveAllPeersScope: Codable, Equatable {
    let profile: String
    let accountRecord: Int64
    let user: Int64
    let sourceIdentity: Data

    var isValid: Bool {
        !profile.isEmpty && profile.utf8.count <= 256 && user > 0 && sourceIdentity.count == 32
    }
}

struct ArchiveAllPeersCheckpoint: Codable, Equatable {
    let scope: ArchiveAllPeersScope
    var cursor: String?
    var generation: UInt64
    var scanning: Bool
    var pending: [String]
    var retained: [String]
    var confirmed: [Int64]

    static let maxPending = 100
    static let maxRetained = 1000
    static let maxConfirmed = 1000

    static func validToken(_ value: String, exactLength: Int? = nil) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 256, exactLength.map({ bytes.count == $0 }) ?? true else { return false }
        return bytes.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    var isValid: Bool {
        scope.isValid && (cursor.map { Self.validToken($0) } ?? true)
            && (scanning || cursor == nil)
            && pending.count <= Self.maxPending && retained.count <= Self.maxRetained && confirmed.count <= Self.maxConfirmed
            && pending.allSatisfy { Self.validToken($0, exactLength: 34) }
            && retained.allSatisfy { Self.validToken($0, exactLength: 34) }
            && Set(pending).count == pending.count && Set(retained).count == retained.count
            && Set(confirmed).count == confirmed.count && confirmed.allSatisfy { $0 != 0 && $0 != Int64.min }
            && (scanning || retained.isEmpty)
    }
}

protocol ArchiveAllPeersStorage {
    func load() throws -> Data?
    @discardableResult func compareAndSave(expected: Data?, next: ArchiveAllPeersCheckpoint) throws -> Data
}

enum ArchiveAllPeersError: Error {
    case invalidScope
    case invalidCheckpoint
    case stalePage
    case capacity
    case invalidTransition
    case invalidated
}

final class ArchiveAllPeersQueue {
    private let queue = DispatchQueue(label: "ArchiveAllPeersQueue")
    private let storage: ArchiveAllPeersStorage
    private var state: ArchiveAllPeersCheckpoint
    private var persistedBytes: Data?
    private var invalidated = false

    init(scope: ArchiveAllPeersScope, storage: ArchiveAllPeersStorage, saved: ArchiveAllPeersCheckpoint?, bytes: Data?) throws {
        guard scope.isValid else { throw ArchiveAllPeersError.invalidScope }
        guard (saved == nil) == (bytes == nil) else { throw ArchiveAllPeersError.invalidCheckpoint }
        self.storage = storage
        self.persistedBytes = bytes
        if let saved {
            guard saved.scope == scope else { throw ArchiveAllPeersError.invalidScope }
            guard saved.isValid else { throw ArchiveAllPeersError.invalidCheckpoint }
            state = saved
        } else {
            state = ArchiveAllPeersCheckpoint(scope: scope, cursor: nil, generation: 0, scanning: true, pending: [], retained: [], confirmed: [])
        }
    }

    var checkpoint: ArchiveAllPeersCheckpoint { queue.sync { state } }
    var isValid: Bool { queue.sync { !invalidated } }
    var isComplete: Bool { queue.sync { !invalidated && !state.scanning && state.pending.isEmpty && state.retained.isEmpty && state.confirmed.isEmpty } }

    private func transition(_ update: (inout ArchiveAllPeersCheckpoint) throws -> Void) throws {
        try queue.sync {
            guard !invalidated else { throw ArchiveAllPeersError.invalidated }
            var next = state
            try update(&next)
            guard next.isValid else { throw ArchiveAllPeersError.invalidCheckpoint }
            do {
                persistedBytes = try storage.compareAndSave(expected: persistedBytes, next: next)
                state = next
            } catch {
                invalidated = true
                throw error
            }
        }
    }

    func applyPage(generation: UInt64, expectedCursor: String?, peerIds: [Int64], deferred: [String], nextCursor: String?) throws {
        try transition { next in
            guard next.scanning, next.generation == generation, next.cursor == expectedCursor else { throw ArchiveAllPeersError.stalePage }
            guard peerIds.count + deferred.count <= 100,
                  Set(peerIds).count == peerIds.count, Set(deferred).count == deferred.count,
                  peerIds.allSatisfy({ $0 != 0 && $0 != Int64.min }),
                  deferred.allSatisfy({ ArchiveAllPeersCheckpoint.validToken($0, exactLength: 34) }),
                  nextCursor.map({ ArchiveAllPeersCheckpoint.validToken($0) && $0 != expectedCursor }) ?? true else { throw ArchiveAllPeersError.invalidTransition }
            let pending = Set(next.pending)
            guard pending.isDisjoint(with: Set(deferred)) else { throw ArchiveAllPeersError.invalidTransition }
            guard next.pending.count + deferred.count <= ArchiveAllPeersCheckpoint.maxPending else { throw ArchiveAllPeersError.capacity }
            let existing = Set(next.confirmed)
            let fresh = peerIds.filter { !existing.contains($0) }
            guard next.confirmed.count + fresh.count <= ArchiveAllPeersCheckpoint.maxConfirmed else { throw ArchiveAllPeersError.capacity }
            next.confirmed.append(contentsOf: fresh)
            next.pending.append(contentsOf: deferred)
            next.cursor = nextCursor
            if nextCursor == nil {
                next.scanning = false
                next.retained.removeAll()
            }
        }
    }

    func restartRetainingRetry() throws {
        try transition { next in
            guard next.generation < UInt64.max else { throw ArchiveAllPeersError.capacity }
            let existing = Set(next.retained)
            let additional = next.pending.filter { !existing.contains($0) }
            guard next.retained.count + additional.count <= ArchiveAllPeersCheckpoint.maxRetained else { throw ArchiveAllPeersError.capacity }
            next.retained.append(contentsOf: additional)
            next.pending.removeAll()
            next.cursor = nil
            next.generation += 1
            next.scanning = true
        }
    }

    func resolveRetry(generation: UInt64, _ token: String, peerId: Int64?) throws {
        try transition { next in
            guard next.generation == generation, let index = next.pending.firstIndex(of: token) else { throw ArchiveAllPeersError.invalidTransition }
            if let peerId {
                guard peerId != 0 && peerId != Int64.min else { throw ArchiveAllPeersError.invalidTransition }
                if !next.confirmed.contains(peerId) {
                    guard next.confirmed.count < ArchiveAllPeersCheckpoint.maxConfirmed else { throw ArchiveAllPeersError.capacity }
                    next.confirmed.append(peerId)
                }
            }
            next.pending.remove(at: index)
        }
    }

    func acknowledge(generation: UInt64, peerIds: [Int64]) throws {
        try transition { next in
            let ids = Set(peerIds)
            guard next.generation == generation, ids.count == peerIds.count, ids.isSubset(of: Set(next.confirmed)) else { throw ArchiveAllPeersError.invalidTransition }
            next.confirmed.removeAll { ids.contains($0) }
        }
    }
}
