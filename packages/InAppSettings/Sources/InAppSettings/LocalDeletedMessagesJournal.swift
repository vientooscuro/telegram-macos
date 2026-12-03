import Foundation
import SwiftSignalKit
import TelegramCore

public final class LocalDeletedMessagesJournal {
    public static let shared = LocalDeletedMessagesJournal()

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

    private let queue = DispatchQueue(label: "Telegram.LocalDeletedMessages", qos: .utility)
    private let revision = ValuePromise<Int>(0, ignoreRepeated: true)
    private var revisionNumber = 0
    private var records: [MessageSavingRecord] = []
    private var pendingPaths: [Key: String] = [:]
    private var url: URL?
    private var pendingWrite: DispatchWorkItem?
    private var dirty = false
    private var writable = true

    public init() {}
    public var changes: Signal<Int, NoError> { revision.get() }

    public func start(in directory: URL) {
        queue.async { [self] in
            guard url == nil else { return }
            let destination = directory.appendingPathComponent("message-deleted-history-v1.json", isDirectory: false)
            url = destination
            guard FileManager.default.fileExists(atPath: destination.path) else { return }
            do {
                let data = try Data(contentsOf: destination)
                let saved = try JSONDecoder().decode([MessageSavingRecord].self, from: data)
                records = Array(saved.suffix(5000).filter { $0.kind == .deleted })
                if !records.isEmpty { publishChange() }
            } catch {
                writable = false
            }
        }
    }

    public func append(_ record: MessageSavingRecord) {
        guard record.kind == .deleted else { return }
        queue.async { [self] in
            guard url != nil else { return }
            let key = Key(record)
            let pending = pendingPaths.removeValue(forKey: key)
            let resolved = record.mediaPath ?? pending
            if let index = records.firstIndex(where: { Key($0) == key && $0.text == record.text }) {
                guard records[index].mediaPath == nil, let resolved else { return }
                records[index] = records[index].withMediaPath(resolved)
            } else {
                records.append(resolved.map { record.withMediaPath($0) } ?? record)
                if records.count > 5000 { records.removeFirst(records.count - 5000) }
            }
            scheduleWrite()
            publishChange()
        }
    }

    public func updateMediaPath(account: Int64, peer: Int64, namespace: Int32, message: Int32, path: String) {
        let key = Key(account: account, peer: peer, namespace: namespace, message: message)
        queue.async { [self] in
            let indices = records.indices.filter { Key(records[$0]) == key }
            guard !indices.isEmpty else {
                if pendingPaths.count >= 5000 { pendingPaths.removeAll() }
                pendingPaths[key] = path
                return
            }
            var changed = false
            for index in indices where records[index].mediaPath != path {
                records[index] = records[index].withMediaPath(path)
                changed = true
            }
            if changed { scheduleWrite() }
            publishChange()
        }
    }

    public func records(account: Int64, peer: Int64) -> [MessageSavingRecord] {
        queue.sync {
            records.filter { $0.accountPeerId == account && $0.peerId == peer }.sorted {
                $0.date == $1.date ? $0.messageId > $1.messageId : $0.date > $1.date
            }
        }
    }

    public func flush() {
        queue.sync {
            pendingWrite?.cancel()
            pendingWrite = nil
            write()
        }
    }

    private func scheduleWrite() {
        dirty = true
        guard pendingWrite == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingWrite = nil
            self?.write()
        }
        pendingWrite = work
        queue.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func write() {
        guard dirty, writable, let url else { return }
        do {
            try JSONEncoder().encode(records).write(to: url, options: .atomic)
            dirty = false
        } catch {}
    }

    private func publishChange() {
        revisionNumber &+= 1
        revision.set(revisionNumber)
    }
}
