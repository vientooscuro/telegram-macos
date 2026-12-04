import Foundation
import SwiftSignalKit
import TelegramCore

public final class LocalEditHistoryJournal {
    public static let shared = LocalEditHistoryJournal()
    public enum BackupError: Error { case unavailable, changed, tooLarge }
    public struct BackupSnapshot {
        public let records: [MessageSavingRecord]
        public let revision: Int
    }
    public struct BackupPage {
        public let records: [MessageSavingRecord]
        public let nextCursor: Int64?
        public let through: Int64
        public let revision: Int
        public let databaseId: String
    }

    private enum Operation {
        case append(MessageSavingRecord)
        case remove(id: String, account: Int64, peer: Int64, namespace: Int32, message: Int32)
    }

    private final class LookupState {
        var reader: LocalEditHistoryLookup?
    }

    private let queue = DispatchQueue(label: "Telegram.LocalEditHistory", qos: .utility)
    private let lookup = Atomic(value: LookupState())
    private let revision = ValuePromise<Int>(0, ignoreRepeated: true)
    private var revisionNumber = 0
    private var directory: URL?
    private var database: LocalEditHistoryDatabase?
    private var observedDataVersion: Int32?
    private var failed = false
    private var operations: [Operation] = []
    private var retryWork: DispatchWorkItem?
    private var legacyMigration: LocalEditHistoryDatabase.LegacyMigration?
    private var cancelLegacy: (() -> Void)?

    public init() {}
    public var changes: Signal<Int, NoError> { revision.get() }

    public func start(in directory: URL) {
        queue.async { [self] in
            guard self.directory == nil else { return }
            self.directory = directory
            drain()
        }
    }

    public func append(_ record: MessageSavingRecord) {
        guard record.kind == .edited else { return }
        queue.async { [self] in
            operations.append(.append(record))
            drain()
        }
    }

    public func remove(id: String, account: Int64, peer: Int64, namespace: Int32, message: Int32) {
        queue.async { [self] in
            operations.append(.remove(id: id, account: account, peer: peer, namespace: namespace, message: message))
            drain()
        }
    }

    public func hasEdits(account: Int64, peer: Int64, namespace: Int32, message: Int32) -> Bool {
        lookup.with { $0.reader?.hasEdits(account: account, peer: peer, namespace: namespace, message: message) ?? false }
    }

    public func edits(account: Int64, peer: Int64, namespace: Int32, message: Int32) -> [MessageSavingRecord] {
        queue.sync {
            guard let database, !failed else { return [] }
            return (try? database.edits(account: account, peer: peer, namespace: namespace, message: message)) ?? []
        }
    }

    public func backupSnapshot(account: Int64) -> Result<BackupSnapshot, BackupError> {
        queue.sync {
            do {
                guard let database, !failed, operations.isEmpty else { return .failure(.unavailable) }
                guard legacyMigration == nil, try database.legacyIsCurrent() else { drain(); return .failure(.unavailable) }
                try refreshExternalChange(database)
                let snapshotRevision = revisionNumber
                let page = try database.page(account: account, after: 0, through: nil, limit: 5001)
                try refreshExternalChange(database)
                guard snapshotRevision == revisionNumber else { return .failure(.changed) }
                guard page.records.count <= 5000 else { return .failure(.tooLarge) }
                return .success(.init(records: page.records, revision: revisionNumber))
            } catch { return .failure(.unavailable) }
        }
    }

    public func backupPage(account: Int64, after cursor: Int64? = nil, through: Int64? = nil, revision: Int? = nil, limit: Int = 128) -> Result<BackupPage, BackupError> {
        queue.sync {
            do {
                guard let database, !failed, operations.isEmpty else { return .failure(.unavailable) }
                guard legacyMigration == nil, try database.legacyIsCurrent() else { drain(); return .failure(.unavailable) }
                try refreshExternalChange(database)
                if cursor != nil || through != nil || revision != nil {
                    guard cursor != nil, through != nil, revision == revisionNumber else { return .failure(.changed) }
                }
                let snapshotRevision = revisionNumber
                let page = try database.page(account: account, after: cursor ?? 0, through: through, limit: max(1, min(limit, 500)))
                try refreshExternalChange(database)
                guard snapshotRevision == revisionNumber else { return .failure(.changed) }
                return .success(.init(records: page.records, nextCursor: page.cursor, through: page.through, revision: revisionNumber, databaseId: database.identity))
            } catch { return .failure(.unavailable) }
        }
    }

    public func backupPeers(account: Int64, isCancelled: () -> Bool) -> Result<Set<Int64>, BackupError>? {
        var peers = Set<Int64>()
        var cursor: Int64?
        var through: Int64?
        var revision: Int?
        var identity: String?
        repeat {
            guard !isCancelled() else { return nil }
            let page: BackupPage
            switch backupPage(account: account, after: cursor, through: through, revision: revision) {
            case let .success(value): page = value
            case let .failure(error): return .failure(error)
            }
            guard identity == nil || identity == page.databaseId else { return .failure(.changed) }
            peers.formUnion(page.records.map(\.peerId))
            cursor = page.nextCursor
            through = page.through
            revision = page.revision
            identity = page.databaseId
        } while cursor != nil
        guard !isCancelled() else { return nil }
        guard let revision, isBackupSnapshotCurrent(revision) else { return .failure(.changed) }
        return .success(peers)
    }

    public func isBackupSnapshotCurrent(_ revision: Int) -> Bool {
        queue.sync {
            guard let database, !failed, operations.isEmpty else { return false }
            do {
                guard legacyMigration == nil, try database.legacyIsCurrent() else { drain(); return false }
                try refreshExternalChange(database)
                return revisionNumber == revision
            } catch { return false }
        }
    }

    @discardableResult
    public func flush() -> Bool {
        queue.sync {
            drain()
            return database != nil && !failed && operations.isEmpty && legacyMigration == nil
        }
    }

    private func drain() {
        guard let directory else { return }
        retryWork?.cancel()
        retryWork = nil
        do {
            let created = database == nil
            if database == nil {
                database = try openDatabase(in: directory)
                observedDataVersion = try database?.dataVersion()
                let reader = try LocalEditHistoryLookup(directory: directory)
                lookup.with { $0.reader = reader }
            }
            guard let database else { throw BackupError.unavailable }
            let changed = try drainOperations(database)
            if changed || created { publishChange() }
            guard legacyMigration == nil else { return }
            if let migration = try database.beginLegacyMigration() {
                legacyMigration = migration
                try requestLegacyPage(database, migration: migration)
                return
            }
            let recovered = failed
            failed = false
            try refreshExternalChange(database)
            if recovered { publishChange() }
            scheduleRetry()
        } catch {
            cancelLegacy?()
            cancelLegacy = nil
            legacyMigration = nil
            database = nil
            observedDataVersion = nil
            lookup.with { $0.reader = nil }
            if !failed { failed = true; publishChange() }
            scheduleRetry()
        }
    }

    private func requestLegacyPage(_ database: LocalEditHistoryDatabase, migration: LocalEditHistoryDatabase.LegacyMigration) throws {
        let expected = migration.offset == 0 ? nil : migration.identity
        guard let cancel = LocalEditLegacyParser.parse(file: migration.file, offset: migration.offset, identity: expected, continuation: migration.continuation, completion: { [weak self, weak database, weak migration] page in
            guard let self, let database, let migration else { return }
            self.queue.async {
                guard self.database === database, self.legacyMigration === migration else { return }
                self.cancelLegacy = nil
                do {
                    guard let page else { throw LocalEditHistoryDatabase.Failure.corrupt }
                    if page.complete, try self.drainOperations(database) { self.publishChange() }
                    if let changed = try database.acceptLegacyPage(page, migration: migration) {
                        let recovered = self.failed
                        self.legacyMigration = nil
                        self.failed = false
                        if changed || recovered { self.publishChange() }
                        self.drain()
                    } else {
                        try self.requestLegacyPage(database, migration: migration)
                    }
                } catch {
                    self.cancelLegacy?()
                    self.cancelLegacy = nil
                    database.discardLegacyStage()
                    self.legacyMigration = nil
                    if !self.failed { self.failed = true; self.publishChange() }
                    self.scheduleRetry()
                }
            }
        }) else { throw LocalEditHistoryDatabase.Failure.unavailable }
        cancelLegacy = cancel
    }

    private func drainOperations(_ database: LocalEditHistoryDatabase) throws -> Bool {
        var changed = false
        while !operations.isEmpty {
            switch operations[0] {
            case let .append(record):
                changed = try database.insert(record) || changed
            case let .remove(id, account, peer, namespace, message):
                changed = try database.remove(id: id, account: account, peer: peer, namespace: namespace, message: message) || changed
            }
            operations.removeFirst()
        }
        return changed
    }

    private func openDatabase(in directory: URL) throws -> LocalEditHistoryDatabase {
        for attempt in 0..<4 {
            do {
                return try LocalEditHistoryDatabase(directory: directory)
            } catch LocalEditHistoryDatabase.Failure.unavailable where attempt < 3 {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        throw BackupError.unavailable
    }

    private func scheduleRetry() {
        guard retryWork == nil, directory != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.drain() }
        retryWork = work
        queue.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func refreshExternalChange(_ database: LocalEditHistoryDatabase) throws {
        let current = try database.dataVersion()
        if let observedDataVersion, observedDataVersion != current { publishChange() }
        observedDataVersion = current
    }

    func notifyExternalRestore() {
        queue.async { [weak self] in
            guard let self, let database = self.database, !self.failed else { return }
            try? self.refreshExternalChange(database)
        }
    }

    private func publishChange() {
        revisionNumber &+= 1
        revision.set(revisionNumber)
    }
}
