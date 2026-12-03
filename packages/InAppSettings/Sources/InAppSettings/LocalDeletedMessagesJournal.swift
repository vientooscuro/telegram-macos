import Foundation
import SwiftSignalKit
import TelegramCore

struct LocalDeletedMessagesPeer: Hashable {
    let account: Int64
    let peer: Int64
}

struct LocalDeletedMessagesChange: Equatable {
    let revision: Int
    let peers: Set<LocalDeletedMessagesPeer>?

    func affects(account: Int64, peer: Int64) -> Bool {
        return peers?.contains(LocalDeletedMessagesPeer(account: account, peer: peer)) ?? true
    }
}

public final class LocalDeletedMessagesJournal {
    public static let shared = LocalDeletedMessagesJournal()

    public enum StorageError: Error { case unavailable }

    public struct Page {
        public let records: [MessageSavingRecord]
        public let nextCursor: Int64?
        public let through: Int64
        public let databaseId: String
        public let sequences: [Int64]
        public let eventTimes: [Int32]
        public let sourceRanks: [Int32]
    }

    public struct CatalogEntry {
        public let peer: Int64
        public let count: Int
        public let latest: MessageSavingRecord
        public let matchesSearch: Bool
    }

    private enum Operation {
        case append(MessageSavingRecord)
        case media(account: Int64, peer: Int64, namespace: Int32, message: Int32, path: String)
    }

    private let queue = DispatchQueue(label: "Telegram.LocalDeletedMessages", qos: .utility)
    private let revision = ValuePromise<Int>(0, ignoreRepeated: true)
    private let scopedRevision = ValuePromise<LocalDeletedMessagesChange>(LocalDeletedMessagesChange(revision: 0, peers: nil), ignoreRepeated: true)
    private var revisionNumber = 0
    private var database: LocalDeletedMessagesDatabase?
    private var directory: URL?
    private var operations: [Operation] = []
    private var retryWork: DispatchWorkItem?
    private var failed = false

    public init() {}
    public var changes: Signal<Int, NoError> { revision.get() }

    public func changes(account: Int64, peer: Int64) -> Signal<Int, NoError> {
        var relevantRevision = 0
        return scopedRevision.get()
        |> deliverOnMainQueue
        |> map { change in
            if change.affects(account: account, peer: peer) {
                relevantRevision = change.revision
            }
            return relevantRevision
        }
        |> distinctUntilChanged
    }

    public func start(in directory: URL) {
        queue.async { [self] in
            guard self.directory == nil else { return }
            self.directory = directory
            drain()
        }
    }

    public func append(_ record: MessageSavingRecord) {
        guard record.kind == .deleted else { return }
        queue.async { [self] in
            operations.append(.append(record))
            drain()
        }
    }

    public func updateMediaPath(account: Int64, peer: Int64, namespace: Int32, message: Int32, path: String) {
        queue.async { [self] in
            operations.append(.media(account: account, peer: peer, namespace: namespace, message: message, path: path))
            drain()
        }
    }

    public func records(account: Int64, peer: Int64) -> Result<[MessageSavingRecord], StorageError> {
        queue.sync {
            do {
                guard let database, !failed else { throw StorageError.unavailable }
                if try database.refreshLegacy() { publishChange() }
                return .success(try database.preview(account: account, peer: peer, limit: 200))
            } catch {
                markFailed()
                return .failure(.unavailable)
            }
        }
    }

    public func catalog(account: Int64, search: String) -> Result<[CatalogEntry], StorageError> {
        queue.sync {
            do {
                guard let database, !failed else { throw StorageError.unavailable }
                if try database.refreshLegacy() { publishChange() }
                return .success(try database.catalog(account: account, search: search))
            } catch {
                markFailed()
                return .failure(.unavailable)
            }
        }
    }

    public func page(account: Int64, peer: Int64, after cursor: Int64?, through: Int64? = nil, limit: Int = 200) -> Result<Page, StorageError> {
        queue.sync {
            do {
                guard let database, !failed else { throw StorageError.unavailable }
                if try database.refreshLegacy() { publishChange() }
                return .success(try database.page(account: account, peer: peer, after: cursor ?? 0, through: through, limit: max(1, min(limit, 500))))
            } catch {
                markFailed()
                return .failure(.unavailable)
            }
        }
    }

    public func retry() {
        queue.async { [self] in drain() }
    }

    @discardableResult
    public func flush() -> Bool {
        queue.sync {
            drain()
            return !failed && database != nil && operations.isEmpty
        }
    }

    private func drain() {
        guard let directory else { return }
        retryWork?.cancel()
        retryWork = nil
        do {
            if database == nil { database = try LocalDeletedMessagesDatabase(directory: directory) }
            guard let database else { throw StorageError.unavailable }
            var count = 0
            let legacyChanged = try database.refreshLegacy()
            var changedPeers = Set<LocalDeletedMessagesPeer>()
            do {
                for operation in operations {
                    switch operation {
                    case let .append(record):
                        if try database.append(record) {
                            changedPeers.insert(LocalDeletedMessagesPeer(account: record.accountPeerId, peer: record.peerId))
                        }
                    case let .media(account, peer, namespace, message, path):
                        if try database.updateMediaPath(account: account, peer: peer, namespace: namespace, message: message, path: path) {
                            changedPeers.insert(LocalDeletedMessagesPeer(account: account, peer: peer))
                        }
                    }
                    count += 1
                }
            } catch {
                if count > 0 { operations.removeFirst(count) }
                throw error
            }
            if count > 0 { operations.removeFirst(count) }
            let recovered = failed
            failed = false
            if recovered || legacyChanged || revisionNumber == 0 {
                publishChange()
            } else if !changedPeers.isEmpty {
                publishChange(peers: changedPeers)
            }
            scheduleRetry()
        } catch {
            database = nil
            markFailed()
        }
    }

    private func markFailed() {
        database = nil
        if !failed {
            failed = true
            publishChange()
        }
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard retryWork == nil, directory != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.retryWork = nil
            self?.drain()
        }
        retryWork = work
        queue.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func publishChange(peers: Set<LocalDeletedMessagesPeer>? = nil) {
        revisionNumber &+= 1
        revision.set(revisionNumber)
        scopedRevision.set(LocalDeletedMessagesChange(revision: revisionNumber, peers: peers))
    }
}
