import Foundation

protocol ArchiveAllPeersSpoolOperations {
    func enqueue(_ peers: [Int64]) throws
    func deferPeer(_ peer: Int64) throws
    func remove(_ peer: Int64) throws
    func rearm() throws
    func next(_ completion: @escaping (ArchiveAllPeersCoordinator.SpoolResult) -> Void) -> ArchiveAllPeersCoordinator.Cancel
}

final class ArchiveAllPeersCoordinator {
    enum PageResult {
        case page(peerIds: [Int64], deferred: [String], nextCursor: String?)
        case restart
        case unavailable
    }
    enum SpoolResult { case peer(Int64), waiting, empty, unavailable }
    enum RetryResult {
        case available(Int64)
        case denied
        case restart
        case unavailable
    }
    typealias Cancel = () -> Void
    typealias Fetch = (String?, [String], Int, Int, @escaping (PageResult) -> Void) -> Cancel
    typealias Retry = (String, @escaping (RetryResult) -> Void) -> Cancel
    typealias Restore = (Int64, @escaping (Bool) -> Void) -> Cancel
    private let queue: ArchiveAllPeersQueue
    private let spool: ArchiveAllPeersSpoolOperations
    private let authorized: () -> Bool
    private let fetch: Fetch
    private let retry: Retry
    private let restore: Restore
    private let finished: () -> Void
    private let worker: (@escaping () -> Void) -> Void
    private let commitGate = DispatchQueue(label: "ArchiveAllPeersCoordinator.commitGate")
    private var gateRunning = false
    private var gateEpoch: UInt64 = 0
    private var running = false
    private var epoch: UInt64 = 0
    private var current: UUID?
    private var cancelCurrent: Cancel?
    private var attemptedPeers: Set<Int64> = []
    private var attemptedRetry: Set<String> = []
    private var fetchUnavailable = false

    init(queue: ArchiveAllPeersQueue, spool: ArchiveAllPeersSpoolOperations, authorized: @escaping () -> Bool, fetch: @escaping Fetch,
         retry: @escaping Retry, restore: @escaping Restore, finished: @escaping () -> Void,
         worker: @escaping (@escaping () -> Void) -> Void = { work in DispatchQueue.global(qos: .utility).async(execute: work) }) {
        self.queue = queue; self.spool = spool; self.authorized = authorized; self.fetch = fetch; self.retry = retry
        self.restore = restore; self.finished = finished; self.worker = worker
    }

    func start() {
        guard !running, queue.isValid, authorized() else { return }
        running = true
        commitGate.sync { gateRunning = true; gateEpoch = epoch }
        attemptedPeers.removeAll(); attemptedRetry.removeAll(); fetchUnavailable = false
        commit { try self.spool.rearm() }
    }

    func restartCompleted() {
        guard !running, queue.isValid, queue.isComplete, authorized() else { return }
        running = true
        commitGate.sync { gateRunning = true; gateEpoch = epoch }
        attemptedPeers.removeAll(); attemptedRetry.removeAll(); fetchUnavailable = false
        commit { try self.queue.restartRetainingRetry() }
    }

    func stop() {
        running = false
        epoch &+= 1
        commitGate.sync { gateRunning = false; gateEpoch = epoch }
        current = nil
        let cancel = cancelCurrent; cancelCurrent = nil; cancel?()
    }

    private func valid(_ id: UUID, _ captured: UInt64) -> Bool {
        guard running, current == id, epoch == captured, queue.isValid else { return false }
        guard authorized() else { stop(); return false }
        return true
    }

    private func begin(_ operation: (@escaping () -> Bool) -> Cancel) {
        let id = UUID(), captured = epoch
        current = id
        let cancel = operation { [weak self] in
            guard let self, self.valid(id, captured) else { return false }
            self.current = nil; self.cancelCurrent = nil
            return true
        }
        if current == id { cancelCurrent = cancel }
    }

    private func commit(_ change: @escaping () throws -> Void) {
        let captured = epoch
        worker { [weak self] in
            guard let self else { return }
            let permitted = DispatchQueue.main.sync { self.running && self.epoch == captured && self.queue.isValid && self.authorized() }
            guard permitted else {
                DispatchQueue.main.async {
                    if self.running && self.epoch == captured { self.stop() }
                }
                return
            }
            let result: Result<Void, Error>? = self.commitGate.sync {
                guard self.gateRunning, self.gateEpoch == captured else { return nil }
                return Result { try change() }
            }
            guard let result else { return }
            DispatchQueue.main.async {
                guard self.running, self.epoch == captured else { return }
                guard self.authorized() else { self.stop(); return }
                switch result {
                case .success: self.pump()
                case .failure: self.stop()
                }
            }
        }
    }

    private func pump() {
        guard running, current == nil, queue.isValid, authorized() else { if running && !authorized() { stop() }; return }
        let state = queue.checkpoint
        if let peer = state.confirmed.first(where: { !attemptedPeers.contains($0) }) {
            attemptedPeers.insert(peer)
            begin { valid in
                restore(peer) { [weak self] success in
                    guard let self, valid() else { return }
                    if success {
                        self.commit { try self.queue.acknowledge(generation: state.generation, peerIds: [peer]) }
                    } else { self.pump() }
                }
            }
            return
        }
        if state.scanning && !fetchUnavailable && state.confirmed.count < ArchiveAllPeersCheckpoint.maxConfirmed {
            let capacity = ArchiveAllPeersCheckpoint.maxPending - state.pending.count
            let limit = min(100, ArchiveAllPeersCheckpoint.maxConfirmed - state.confirmed.count)
            begin { valid in
                fetch(state.cursor, state.pending, limit, min(capacity, limit)) { [weak self] result in
                    guard let self, valid() else { return }
                    switch result {
                    case let .page(peers, deferred, next):
                        self.commit {
                            try self.spool.enqueue(peers)
                            try self.queue.applyPage(generation: state.generation, expectedCursor: state.cursor, peerIds: [], deferred: deferred, nextCursor: next)
                        }
                    case .restart:
                        self.attemptedPeers.removeAll(); self.attemptedRetry.removeAll(); self.fetchUnavailable = false
                        self.commit { try self.queue.restartRetainingRetry() }
                    case .unavailable:
                        self.fetchUnavailable = true
                        self.pump()
                    }
                }
            }
            return
        }
        if let token = state.pending.first(where: { !attemptedRetry.contains($0) }) {
            attemptedRetry.insert(token)
            begin { valid in
                retry(token) { [weak self] result in
                    guard let self, valid() else { return }
                    switch result {
                    case let .available(peer):
                        self.commit {
                            try self.spool.enqueue([peer])
                            try self.queue.resolveRetry(generation: state.generation, token, peerId: nil)
                        }
                    case .denied:
                        self.commit { try self.queue.resolveRetry(generation: state.generation, token, peerId: nil) }
                    case .restart:
                        self.attemptedPeers.removeAll(); self.attemptedRetry.removeAll(); self.fetchUnavailable = false
                        self.commit { try self.queue.restartRetainingRetry() }
                    case .unavailable:
                        self.pump()
                    }
                }
            }
            return
        }
        begin { valid in
            spool.next { [weak self] result in
                guard let self, valid() else { return }
                switch result {
                case let .peer(peer):
                    self.begin { valid in
                        self.restore(peer) { [weak self] success in
                            guard let self, valid() else { return }
                            if success { self.commit { try self.spool.remove(peer) } }
                            else { self.commit { try self.spool.deferPeer(peer) } }
                        }
                    }
                case .empty:
                    self.running = false
                    if self.queue.isComplete { self.finished() }
                case .waiting, .unavailable:
                    self.running = false
                }
            }
        }
    }
}
