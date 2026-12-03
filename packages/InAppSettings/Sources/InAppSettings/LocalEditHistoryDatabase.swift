import Darwin
import Foundation
import SQLite3
import TelegramCore

final class LocalEditHistoryLookup {
    private var db: OpaquePointer?

    init(directory: URL) throws {
        let path = directory.appendingPathComponent("message-edit-history-v2.sqlite3").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            db = nil
            throw LocalEditHistoryDatabase.Failure.unavailable
        }
        sqlite3_busy_timeout(db, 0)
    }

    deinit { if let db { sqlite3_close_v2(db) } }

    func hasEdits(account: Int64, peer: Int64, namespace: Int32, message: Int32) -> Bool {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, "select 1 from edit_events where account = ? and peer = ? and namespace = ? and message = ? limit 1", -1, &query, nil) == SQLITE_OK, let query else { return false }
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account)
        sqlite3_bind_int64(query, 2, peer)
        sqlite3_bind_int(query, 3, namespace)
        sqlite3_bind_int(query, 4, message)
        return sqlite3_step(query) == SQLITE_ROW
    }
}

final class LocalEditHistoryDatabase {
    enum Failure: Error { case unavailable, corrupt }
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private(set) var identity = ""

    init(directory: URL) throws {
        let path = directory.appendingPathComponent("message-edit-history-v2.sqlite3").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            db = nil
            throw Failure.unavailable
        }
        do {
            sqlite3_busy_timeout(db, 5000)
            try execute("pragma journal_mode = wal")
            try execute("pragma synchronous = full")
            try execute("create table if not exists edit_events (account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, payload blob not null, unique(account, peer, namespace, message, event_id))")
            try execute("create index if not exists edit_events_message on edit_events(account, peer, namespace, message)")
            try execute("create table if not exists edit_metadata (key text primary key, value text not null)")
            try execute("insert or ignore into edit_metadata(key, value) values ('identity', '\(UUID().uuidString)')")
            let identityStatement = try statement("select value from edit_metadata where key = 'identity'")
            defer { sqlite3_finalize(identityStatement) }
            guard sqlite3_step(identityStatement) == SQLITE_ROW, let value = sqlite3_column_text(identityStatement, 0) else { throw Failure.corrupt }
            identity = String(cString: value)
            try migrate(directory.appendingPathComponent("message-edit-history-v1.json"))
        } catch {
            if let db { sqlite3_close_v2(db) }
            db = nil
            throw error
        }
    }

    deinit { if let db { sqlite3_close_v2(db) } }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.unavailable }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK, let result else { throw Failure.unavailable }
        return result
    }

    private func transaction<T>(_ work: () throws -> T) throws -> T {
        try execute("begin immediate")
        do {
            let value = try work()
            try execute("commit")
            return value
        } catch {
            try? execute("rollback")
            throw error
        }
    }

    private func migrate(_ legacy: URL) throws {
        let query = try statement("select value from edit_metadata where key = 'json_migrated'")
        let status = sqlite3_step(query)
        sqlite3_finalize(query)
        guard status == SQLITE_DONE || status == SQLITE_ROW else { throw Failure.unavailable }
        guard status == SQLITE_DONE else { return }
        let fingerprint = try legacyFingerprint(legacy)
        let saved: [MessageSavingRecord]
        if fingerprint != "absent" {
            saved = try JSONDecoder().decode([MessageSavingRecord].self, from: Data(contentsOf: legacy))
        } else {
            saved = []
        }
        guard try legacyFingerprint(legacy) == fingerprint else { throw Failure.unavailable }
        try transaction {
            let marker = try statement("select value from edit_metadata where key = 'json_migrated'")
            let current = sqlite3_step(marker)
            sqlite3_finalize(marker)
            guard current == SQLITE_ROW || current == SQLITE_DONE else { throw Failure.unavailable }
            guard current == SQLITE_DONE else { return }
            guard try legacyFingerprint(legacy) == fingerprint else { throw Failure.unavailable }
            for record in saved where record.kind == .edited {
                guard try insert(record, suppressDuplicate: false) else { throw Failure.corrupt }
            }
            try execute("insert into edit_metadata(key, value) values ('json_migrated', '1')")
            guard try legacyFingerprint(legacy) == fingerprint else { throw Failure.unavailable }
        }
    }

    private func legacyFingerprint(_ legacy: URL) throws -> String {
        var info = stat()
        let result = legacy.path.withCString { lstat($0, &info) }
        if result != 0 {
            guard errno == ENOENT else { throw Failure.unavailable }
            return "absent"
        }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    func dataVersion() throws -> Int32 {
        let query = try statement("pragma data_version")
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW else { throw Failure.unavailable }
        return sqlite3_column_int(query, 0)
    }

    private func bind(_ statement: OpaquePointer, account: Int64, peer: Int64, namespace: Int32, message: Int32) {
        sqlite3_bind_int64(statement, 1, account)
        sqlite3_bind_int64(statement, 2, peer)
        sqlite3_bind_int(statement, 3, namespace)
        sqlite3_bind_int(statement, 4, message)
    }

    private func decode(_ statement: OpaquePointer, at column: Int32) throws -> MessageSavingRecord {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { throw Failure.corrupt }
        return try JSONDecoder().decode(MessageSavingRecord.self, from: Data(bytes: bytes, count: count))
    }

    func insert(_ record: MessageSavingRecord, suppressDuplicate: Bool = true) throws -> Bool {
        if suppressDuplicate {
            let latest = try statement("select payload from edit_events where account = ? and peer = ? and namespace = ? and message = ? order by rowid desc limit 1")
            defer { sqlite3_finalize(latest) }
            bind(latest, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
            let status = sqlite3_step(latest)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.unavailable }
            if status == SQLITE_ROW, try decode(latest, at: 0).text == record.text { return false }
        }
        let query = try statement("insert or ignore into edit_events(account, peer, namespace, message, event_id, payload) values (?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(query) }
        bind(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        guard sqlite3_bind_text(query, 5, record.id, -1, transient) == SQLITE_OK else { throw Failure.unavailable }
        let payload = try JSONEncoder().encode(record)
        guard payload.count <= Int(Int32.max) else { throw Failure.unavailable }
        let result = payload.withUnsafeBytes { sqlite3_bind_blob(query, 6, $0.baseAddress, Int32($0.count), transient) }
        guard result == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw Failure.unavailable }
        return sqlite3_changes(db) != 0
    }

    func remove(id: String, account: Int64, peer: Int64, namespace: Int32, message: Int32) throws -> Bool {
        let query = try statement("delete from edit_events where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        defer { sqlite3_finalize(query) }
        bind(query, account: account, peer: peer, namespace: namespace, message: message)
        guard sqlite3_bind_text(query, 5, id, -1, transient) == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw Failure.unavailable }
        return sqlite3_changes(db) != 0
    }

    func hasEdits(account: Int64, peer: Int64, namespace: Int32, message: Int32) throws -> Bool {
        let query = try statement("select 1 from edit_events where account = ? and peer = ? and namespace = ? and message = ? limit 1")
        defer { sqlite3_finalize(query) }
        bind(query, account: account, peer: peer, namespace: namespace, message: message)
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.unavailable }
        return status == SQLITE_ROW
    }

    func edits(account: Int64, peer: Int64, namespace: Int32, message: Int32) throws -> [MessageSavingRecord] {
        let query = try statement("select payload from edit_events where account = ? and peer = ? and namespace = ? and message = ? order by rowid desc")
        defer { sqlite3_finalize(query) }
        bind(query, account: account, peer: peer, namespace: namespace, message: message)
        var records: [MessageSavingRecord] = []
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { return records }
            guard status == SQLITE_ROW else { throw Failure.unavailable }
            records.append(try decode(query, at: 0))
        }
    }

    func page(account: Int64, after: Int64, through: Int64?, limit: Int) throws -> (records: [MessageSavingRecord], cursor: Int64?, through: Int64) {
        let upper: Int64
        if let through {
            upper = through
        } else {
            let maximum = try statement("select coalesce(max(rowid), 0) from edit_events where account = ?")
            sqlite3_bind_int64(maximum, 1, account)
            guard sqlite3_step(maximum) == SQLITE_ROW else { sqlite3_finalize(maximum); throw Failure.unavailable }
            upper = sqlite3_column_int64(maximum, 0)
            sqlite3_finalize(maximum)
        }
        let query = try statement("select rowid, payload from edit_events where account = ? and rowid > ? and rowid <= ? order by rowid limit ?")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account)
        sqlite3_bind_int64(query, 2, after)
        sqlite3_bind_int64(query, 3, upper)
        sqlite3_bind_int(query, 4, Int32(limit))
        var records: [MessageSavingRecord] = []
        var cursor: Int64?
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { return (records, records.count == limit ? cursor : nil, upper) }
            guard status == SQLITE_ROW else { throw Failure.unavailable }
            cursor = sqlite3_column_int64(query, 0)
            records.append(try decode(query, at: 1))
        }
    }
}
