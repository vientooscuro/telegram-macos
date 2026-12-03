import Foundation
import SwiftSignalKit
import TelegramCore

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

    private enum Operation {
        case append(MessageSavingRecord)
        case media(account: Int64, peer: Int64, namespace: Int32, message: Int32, path: String)
    }

    private let queue = DispatchQueue(label: "Telegram.LocalDeletedMessages", qos: .utility)
    private let revision = ValuePromise<Int>(0, ignoreRepeated: true)
    private var revisionNumber = 0
    private var database: LocalDeletedMessagesDatabase?
    private var directory: URL?
    private var operations: [Operation] = []
    private var retryWork: DispatchWorkItem?
    private var failed = false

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
            var changed = try database.refreshLegacy()
            do {
                for operation in operations {
                    switch operation {
                    case let .append(record): changed = try database.append(record) || changed
                    case let .media(account, peer, namespace, message, path):
                        changed = try database.updateMediaPath(account: account, peer: peer, namespace: namespace, message: message, path: path) || changed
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
            if recovered || changed || revisionNumber == 0 { publishChange() }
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

    private func publishChange() {
        revisionNumber &+= 1
        revision.set(revisionNumber)
    }
}
