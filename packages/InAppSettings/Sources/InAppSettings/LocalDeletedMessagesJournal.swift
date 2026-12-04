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

    public enum StorageError: Error { case unavailable, changed }
    public enum RestoreError: Error { case unavailable, changed, invalidStage, accessChanged, cleanupPending }
    public enum RestoreMode { case merge, replace }
    public enum RestoreOutcome { case applied, alreadyApplied, appliedCleanupPending, alreadyAppliedCleanupPending }

    public struct RestoreCheckpoint {
        let account: Int64
        let revision: Int
        let connection: UUID
        let databaseId: String
        let dataVersion: Int32
        let deletedFingerprint: String
        let editsFingerprint: String
    }

    public struct Page {
        public let records: [MessageSavingRecord]
        public let nextCursor: Int64?
        public let through: Int64
        public let databaseId: String
        public let sequences: [Int64]
        public let eventTimes: [Int32]
        public let sourceRanks: [Int32]
    }

    public struct BackupPage {
        public let records: [MessageSavingRecord]
        public let nextCursor: Int64?
        public let through: Int64
        public let revision: Int
        public let databaseId: String
        public let eventTimes: [Int32]
        public let sourceRanks: [Int32]
    }

    public struct CatalogEntry {
        public let peer: Int64
        public let count: Int
        public let latest: MessageSavingRecord
        public let matchesSearch: Bool
    }

    public struct CatalogPage {
        public let records: [MessageSavingRecord]
        public let nextCursor: Int64?
        public let through: Int64
        public let databaseId: String
    }

    public struct CatalogAccumulator {
        private let search: String
        private var entries: [Int64: CatalogEntry] = [:]

        public init(search: String) {
            self.search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        public mutating func append(_ records: [MessageSavingRecord]) {
            for record in records {
                let matches = search.isEmpty || record.text.localizedCaseInsensitiveContains(search) || record.authorName.localizedCaseInsensitiveContains(search)
                if let old = entries[record.peerId] {
                    let latest = record.date > old.latest.date || (record.date == old.latest.date && record.messageId > old.latest.messageId) ? record : old.latest
                    entries[record.peerId] = CatalogEntry(peer: record.peerId, count: old.count + 1, latest: latest, matchesSearch: old.matchesSearch || matches)
                } else {
                    entries[record.peerId] = CatalogEntry(peer: record.peerId, count: 1, latest: record, matchesSearch: matches)
                }
            }
        }

        public var result: [CatalogEntry] { entries.values.sorted { $0.latest.date > $1.latest.date } }
    }

    public static func scanCatalog(search: String, fetch: (Int64?, Int64?) -> Result<CatalogPage, StorageError>, isCancelled: () -> Bool) -> Result<[CatalogEntry], StorageError>? {
        var cursor: Int64?
        var through: Int64?
        var databaseId: String?
        var accumulator = CatalogAccumulator(search: search)
        repeat {
            guard !isCancelled() else { return nil }
            switch fetch(cursor, through) {
            case .failure:
                return .failure(.unavailable)
            case let .success(page):
                if let databaseId, databaseId != page.databaseId { return .failure(.unavailable) }
                accumulator.append(page.records)
                databaseId = page.databaseId
                through = page.through
                cursor = page.nextCursor
            }
        } while cursor != nil
        guard !isCancelled() else { return nil }
        return .success(accumulator.result)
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
    private var databaseConnection = UUID()
    private var directory: URL?
    private var operations: [Operation] = []
    private var retryWork: DispatchWorkItem?
    private var failed = false

    public init() {}
    public var changes: Signal<Int, NoError> { revision.get() }

    public var restoreStagingRoot: URL? {
        queue.sync { directory.map(LocalMessageRestoreRecovery.stagingRoot(in:)) }
    }

    public func isSyntheticText(_ record: MessageSavingRecord) -> Result<Bool, StorageError> {
        queue.sync {
            do {
                guard let database, !failed, operations.isEmpty else { return .failure(.unavailable) }
                return .success(try database.isSyntheticText(record))
            } catch { return .failure(.unavailable) }
        }
    }

    public func missingAttachmentName(_ record: MessageSavingRecord) -> Result<String?, StorageError> {
        queue.sync {
            do {
                guard let database, !failed, operations.isEmpty else { return .failure(.unavailable) }
                return .success(try database.missingAttachmentName(record))
            } catch { return .failure(.unavailable) }
        }
    }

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

    public func clear(account: Int64, peers: Set<Int64>, through: Int64, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            drain()
            do {
                guard let database, !failed, operations.isEmpty else { throw StorageError.unavailable }
                try database.clear(account: account, peers: peers, through: through)
                publishChange(peers: Set(peers.map { LocalDeletedMessagesPeer(account: account, peer: $0) }))
                DispatchQueue.main.async { completion(true) }
            } catch {
                markFailed()
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    public func remove(account: Int64, peer: Int64, namespace: Int32, message: Int32, eventId: String, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            drain()
            do {
                guard let database, !failed, operations.isEmpty else { throw StorageError.unavailable }
                try database.remove(account: account, peer: peer, namespace: namespace, message: message, eventId: eventId)
                publishChange(peers: [LocalDeletedMessagesPeer(account: account, peer: peer)])
                DispatchQueue.main.async { completion(true) }
            } catch {
                markFailed()
                DispatchQueue.main.async { completion(false) }
            }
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

    public func backupPage(account: Int64, after cursor: Int64? = nil, through: Int64? = nil, revision: Int? = nil, limit: Int = 128) -> Result<BackupPage, StorageError> {
        queue.sync {
            do {
                guard let database, !failed, operations.isEmpty else { throw StorageError.unavailable }
                if try database.refreshLegacy() { publishChange() }
                if cursor != nil || through != nil || revision != nil {
                    guard cursor != nil, through != nil, revision == revisionNumber else { return .failure(.changed) }
                }
                let page = try database.backupPage(account: account, after: cursor ?? 0, through: through, limit: max(1, min(limit, 500)))
                return .success(.init(records: page.records, nextCursor: page.nextCursor, through: page.through, revision: revisionNumber, databaseId: page.databaseId, eventTimes: page.eventTimes, sourceRanks: page.sourceRanks))
            } catch {
                markFailed()
                return .failure(.unavailable)
            }
        }
    }

    public func isBackupSnapshotCurrent(revision: Int, databaseId: String) -> Bool {
        queue.sync {
            do {
                guard let database, !failed, operations.isEmpty else { return false }
                if try database.refreshLegacy() { publishChange() }
                return revisionNumber == revision && database.identity == databaseId
            } catch {
                markFailed()
                return false
            }
        }
    }

    public func catalogPage(account: Int64, after cursor: Int64?, through: Int64?) -> Result<CatalogPage, StorageError> {
        queue.sync {
            do {
                guard let database, !failed else { throw StorageError.unavailable }
                return .success(try database.catalogPage(account: account, after: cursor ?? 0, through: through, limit: 128))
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

    public func restoreCheckpoint(account: Int64, edits: LocalEditHistoryJournal) throws -> RestoreCheckpoint {
        guard edits.flush() else { throw RestoreError.unavailable }
        return try queue.sync {
            drain()
            guard let database, !failed, operations.isEmpty else { throw RestoreError.unavailable }
            do {
                let fingerprints = try database.restoreFingerprints()
                return .init(account: account, revision: revisionNumber, connection: databaseConnection, databaseId: database.identity, dataVersion: try database.dataVersion(), deletedFingerprint: fingerprints.deleted, editsFingerprint: fingerprints.edits)
            } catch { throw RestoreError.unavailable }
        }
    }

    public func preflightRestore(stage: LocalMessageRestoreStage, checkpoint: RestoreCheckpoint, mode: RestoreMode, gate: LocalMessageRestoreAccessGate, isPeerAllowed: @escaping (Int64) -> Bool, isAllowed: @escaping () -> Bool) throws {
        let securedAllowed = { gate.isValid && isAllowed() }
        try stage.withCompleteStage(isAllowed: securedAllowed) { stageURL, account in
            guard account == checkpoint.account else { throw RestoreError.invalidStage }
            try queue.sync {
                guard let database, !failed, operations.isEmpty else { throw RestoreError.unavailable }
                try database.preflightRestore(stageURL: stageURL, checkpoint: checkpoint, currentRevision: revisionNumber, currentConnection: databaseConnection, mode: mode, isPeerAllowed: isPeerAllowed, isAllowed: securedAllowed)
            }
        }
    }

    public func applyRestore(stage: LocalMessageRestoreStage, checkpoint: RestoreCheckpoint, mode: RestoreMode, edits: LocalEditHistoryJournal, targetDirectory: URL, gate: LocalMessageRestoreAccessGate, isPeerAllowed: @escaping (Int64) -> Bool, isAllowed: @escaping () -> Bool) throws -> RestoreOutcome {
        let result: RestoreOutcome
        do {
            result = try applyRestoreRetainingStage(stage: stage, checkpoint: checkpoint, mode: mode, edits: edits, gate: gate, isPeerAllowed: isPeerAllowed, isAllowed: isAllowed)
        } catch {
            let original = error
            do {
                try stage.releaseForRecovery()
                let cleanup = try LocalMessageRestoreRecovery.recover(stageDirectory: stage.directory, stagingRoot: stage.directory.deletingLastPathComponent(), targetDirectory: targetDirectory, deleted: self)
                if cleanup == .committed { return .applied }
                if cleanup == .conflict { throw RestoreError.cleanupPending }
            } catch { throw RestoreError.cleanupPending }
            throw original
        }
        do {
            try stage.releaseForRecovery()
            let cleanup = try LocalMessageRestoreRecovery.recover(stageDirectory: stage.directory, stagingRoot: stage.directory.deletingLastPathComponent(), targetDirectory: targetDirectory, deleted: self)
            guard cleanup == .committed else { return result == .alreadyApplied ? .alreadyAppliedCleanupPending : .appliedCleanupPending }
            return result
        } catch {
            return result == .alreadyApplied ? .alreadyAppliedCleanupPending : .appliedCleanupPending
        }
    }

    func applyRestoreRetainingStage(stage: LocalMessageRestoreStage, checkpoint: RestoreCheckpoint, mode: RestoreMode, edits: LocalEditHistoryJournal, gate: LocalMessageRestoreAccessGate, isPeerAllowed: @escaping (Int64) -> Bool, isAllowed: @escaping () -> Bool) throws -> RestoreOutcome {
        let securedAllowed = { gate.isValid && isAllowed() }
        let result = try stage.withVerifiedStage(isAllowed: securedAllowed) { stageURL, account, session, verify in
            guard account == checkpoint.account else { throw RestoreError.invalidStage }
            return try queue.sync {
                guard let database, !failed, operations.isEmpty else { throw RestoreError.unavailable }
                let result = try database.applyRestore(stageURL: stageURL, session: session, checkpoint: checkpoint, currentRevision: revisionNumber, currentConnection: databaseConnection, mode: mode, gate: gate, verify: verify, isPeerAllowed: isPeerAllowed, isAllowed: securedAllowed)
                if result == .applied { publishChange() }
                return result
            }
        }
        if result == .applied { edits.notifyExternalRestore() }
        return result
    }

    public func wasRestoreApplied(session: String, account: Int64) -> Result<Bool, StorageError> {
        queue.sync {
            do {
                guard let database, !failed else { return .failure(.unavailable) }
                return .success(try database.wasRestoreApplied(session: session, account: account))
            } catch { return .failure(.unavailable) }
        }
    }

    func restoreRecoveryStatus(session: String, account: Int64) throws -> Bool {
        try queue.sync {
            guard let database, !failed, operations.isEmpty else { throw RestoreError.unavailable }
            return try database.restoreRecoveryStatus(session: session, account: account)
        }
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
            if database == nil {
                database = try LocalDeletedMessagesDatabase(directory: directory)
                databaseConnection = UUID()
            }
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
