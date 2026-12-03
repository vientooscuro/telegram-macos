import Foundation
import SwiftSignalKit
import TelegramCore

public final class LocalEditHistoryJournal {
    public static let shared = LocalEditHistoryJournal()
    public enum BackupError: Error { case unavailable }
    public struct BackupSnapshot {
        public let records: [MessageSavingRecord]
        public let revision: Int
    }

    private struct Key: Hashable {
        let account: Int64
        let peer: Int64
        let namespace: Int32
        let message: Int32

        init(account: Int64, peer: Int64, namespace: Int32, message: Int32) {
            self.account = account
            self.peer = peer
            self.namespace = namespace
            self.message = message
        }

        init(_ record: MessageSavingRecord) {
            self.init(account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        }
    }

    private final class Index {
        var records: [Key: [MessageSavingRecord]] = [:]
    }

    private let queue = DispatchQueue(label: "Telegram.LocalEditHistory", qos: .utility)
    private let index = Atomic(value: Index())
    private let revision = ValuePromise<Int>(0, ignoreRepeated: true)
    private var revisionNumber = 0
    private var records: [MessageSavingRecord] = []
    private var url: URL?
    private var pendingWrite: DispatchWorkItem?
    private var dirty = false
    private var loadFailed = false

    public init() {}

    public var changes: Signal<Int, NoError> { revision.get() }

    public func start(in directory: URL) {
        queue.async { [self] in
            guard url == nil else { return }
            let destination = directory.appendingPathComponent("message-edit-history-v1.json", isDirectory: false)
            url = destination
            guard FileManager.default.fileExists(atPath: destination.path) else { return }
            guard let data = try? Data(contentsOf: destination),
                  let saved = try? JSONDecoder().decode([MessageSavingRecord].self, from: data) else {
                loadFailed = true
                return
            }
            for record in saved.suffix(5000) where record.kind == .edited {
                _ = insert(record, suppressDuplicate: false)
            }
            if !records.isEmpty { publishChange() }
        }
    }

    public func append(_ record: MessageSavingRecord) {
        guard record.kind == .edited else { return }
        queue.async { [self] in
            guard url != nil, insert(record) else { return }
            scheduleWrite()
            publishChange()
        }
    }

    public func remove(id: String, account: Int64, peer: Int64, namespace: Int32, message: Int32) {
        let key = Key(account: account, peer: peer, namespace: namespace, message: message)
        queue.async { [self] in
            let removed = index.with { index -> Bool in
                guard let offset = index.records[key]?.firstIndex(where: { $0.id == id }) else { return false }
                index.records[key]?.remove(at: offset)
                if index.records[key]?.isEmpty == true { index.records.removeValue(forKey: key) }
                return true
            }
            guard removed else { return }
            records.removeAll { $0.id == id && Key($0) == key }
            scheduleWrite()
            publishChange()
        }
    }

    public func hasEdits(account: Int64, peer: Int64, namespace: Int32, message: Int32) -> Bool {
        let key = Key(account: account, peer: peer, namespace: namespace, message: message)
        return index.with { $0.records[key]?.isEmpty == false }
    }

    public func edits(account: Int64, peer: Int64, namespace: Int32, message: Int32) -> [MessageSavingRecord] {
        let key = Key(account: account, peer: peer, namespace: namespace, message: message)
        return index.with { $0.records[key].map { Array($0.reversed()) } ?? [] }
    }

    public func backupSnapshot(account: Int64) -> Result<BackupSnapshot, BackupError> {
        queue.sync {
            guard url != nil, !loadFailed else { return .failure(.unavailable) }
            return .success(.init(records: records.filter { $0.accountPeerId == account }, revision: revisionNumber))
        }
    }

    public func isBackupSnapshotCurrent(_ revision: Int) -> Bool {
        queue.sync { url != nil && !loadFailed && revisionNumber == revision }
    }

    public func flush() {
        queue.sync { [self] in
            pendingWrite?.cancel()
            pendingWrite = nil
            write()
        }
    }

    private func insert(_ record: MessageSavingRecord, suppressDuplicate: Bool = true) -> Bool {
        let key = Key(record)
        var related = index.with { $0.records[key] ?? [] }
        guard !suppressDuplicate || related.last?.text != record.text else { return false }
        related.append(record)
        records.append(record)
        if related.count > 32 {
            let oldest = related.removeFirst()
            records.removeAll { $0.id == oldest.id }
        }
        let evicted = records.count > 5000 ? records.removeFirst() : nil
        index.with { index in
            index.records[key] = related
            if let evicted {
                let evictedKey = Key(evicted)
                index.records[evictedKey]?.removeFirst()
                if index.records[evictedKey]?.isEmpty == true {
                    index.records.removeValue(forKey: evictedKey)
                }
            }
        }
        return true
    }

    private func write() {
        guard dirty, let url else { return }
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: url, options: .atomic)
            dirty = false
        } catch {}
    }

    private func scheduleWrite() {
        dirty = true
        guard pendingWrite == nil else { return }
        let write = DispatchWorkItem { [weak self] in
            self?.pendingWrite = nil
            self?.write()
        }
        pendingWrite = write
        queue.asyncAfter(deadline: .now() + 5, execute: write)
    }

    private func publishChange() {
        revisionNumber &+= 1
        revision.set(revisionNumber)
    }
}
