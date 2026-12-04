import Darwin
import Foundation
import SQLite3
import TelegramCore

final class LocalEditHistoryLookup {
    private var db: OpaquePointer?

    init(directory: URL) throws {
        let path = directory.appendingPathComponent("message-deleted-history-v2.sqlite3").path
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
    private let legacy: URL
    private(set) var identity = ""

    init(directory: URL) throws {
        legacy = directory.appendingPathComponent("message-edit-history-v1.json")
        let path = directory.appendingPathComponent("message-deleted-history-v2.sqlite3").path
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
            try execute("create table if not exists edit_legacy_cleared (account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, primary key(account, peer, namespace, message, event_id))")
            try execute("insert or ignore into edit_metadata(key, value) values ('identity', '\(UUID().uuidString)')")
            let identityStatement = try statement("select value from edit_metadata where key = 'identity'")
            defer { sqlite3_finalize(identityStatement) }
            guard sqlite3_step(identityStatement) == SQLITE_ROW, let value = sqlite3_column_text(identityStatement, 0) else { throw Failure.corrupt }
            identity = String(cString: value)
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

    final class LegacyMigration {
        let file: FileHandle
        let fingerprint: String
        let identity: LocalEditLegacyParser.Identity
        var offset: Int64 = 0
        var continuation: Int32 = 0

        init(file: FileHandle, fingerprint: String, identity: LocalEditLegacyParser.Identity) {
            self.file = file; self.fingerprint = fingerprint; self.identity = identity
        }
    }

    func legacyIsCurrent() throws -> Bool {
        let fingerprint = try legacyFingerprint(legacy)
        let query = try statement("select value from edit_metadata where key = 'json_fingerprint'")
        let status = sqlite3_step(query)
        let stored = status == SQLITE_ROW ? sqlite3_column_text(query, 0).map { String(cString: $0) } : nil
        sqlite3_finalize(query)
        guard status == SQLITE_DONE || status == SQLITE_ROW else { throw Failure.unavailable }
        return stored == fingerprint
    }

    func beginLegacyMigration() throws -> LegacyMigration? {
        guard try !legacyIsCurrent() else { return nil }
        let fingerprint = try legacyFingerprint(legacy)
        if fingerprint == "absent" {
            try transaction {
                guard try legacyFingerprint(legacy) == fingerprint else { throw Failure.unavailable }
                let update = try statement("insert or replace into edit_metadata(key, value) values ('json_fingerprint', ?)")
                defer { sqlite3_finalize(update) }
                guard sqlite3_bind_text(update, 1, fingerprint, -1, transient) == SQLITE_OK, sqlite3_step(update) == SQLITE_DONE else { throw Failure.unavailable }
            }
            return nil
        }
        let descriptor = open(legacy.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Failure.unavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let identity = try fileIdentity(descriptor)
        guard identity.size > 0, identity.size <= 8 * 1024 * 1024 * 1024, try legacyFingerprint(legacy) == fingerprint,
              fingerprint == fingerprintFor(identity) else { throw Failure.unavailable }
        try execute("pragma temp_store = file")
        try execute("pragma temp.cache_size = -2048")
        try execute("create temp table if not exists edit_legacy_stage (seq integer primary key, account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, payload blob not null, unique(account, peer, namespace, message, event_id))")
        try execute("delete from temp.edit_legacy_stage")
        return LegacyMigration(file: file, fingerprint: fingerprint, identity: identity)
    }

    func acceptLegacyPage(_ page: LocalEditLegacyParser.Page, migration: LegacyMigration) throws -> Bool? {
        guard page.identity == migration.identity, page.nextOffset > migration.offset,
              page.nextOffset <= migration.identity.size, page.nextOffset - migration.offset <= 4 * 1024 * 1024,
              page.records.count <= 256, (1...4).contains(page.continuation),
              page.complete == (page.nextOffset == migration.identity.size), !page.complete || page.continuation == 4,
              try fileIdentity(migration.file.fileDescriptor) == migration.identity,
              try legacyFingerprint(legacy) == migration.fingerprint else { throw Failure.corrupt }
        try transaction {
            let insert = try statement("insert into temp.edit_legacy_stage(account, peer, namespace, message, event_id, payload) values (?, ?, ?, ?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            var totalBytes = 0
            for payload in page.records {
                guard !payload.isEmpty, payload.count <= 1024 * 1024 else { throw Failure.corrupt }
                let (nextBytes, overflow) = totalBytes.addingReportingOverflow(payload.count)
                guard !overflow, nextBytes <= 8 * 1024 * 1024 else { throw Failure.corrupt }
                totalBytes = nextBytes
                let record = try JSONDecoder().decode(MessageSavingRecord.self, from: payload)
                guard record.kind == .edited else { continue }
                bind(insert, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
                guard sqlite3_bind_text(insert, 5, record.id, -1, transient) == SQLITE_OK,
                      payload.withUnsafeBytes({ sqlite3_bind_blob(insert, 6, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE, sqlite3_reset(insert) == SQLITE_OK else { throw Failure.corrupt }
                sqlite3_clear_bindings(insert)
            }
        }
        migration.offset = page.nextOffset
        migration.continuation = page.continuation
        guard page.complete else { return nil }
        let changed = try transaction {
            let marker = try statement("select value from edit_metadata where key = 'json_fingerprint'")
            let status = sqlite3_step(marker)
            let current = status == SQLITE_ROW ? sqlite3_column_text(marker, 0).map { String(cString: $0) } : nil
            sqlite3_finalize(marker)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.unavailable }
            if current == migration.fingerprint { return false }
            guard try legacyFingerprint(legacy) == migration.fingerprint, try fileIdentity(migration.file.fileDescriptor) == migration.identity else { throw Failure.unavailable }
            let rows = try statement("select payload from temp.edit_legacy_stage order by seq")
            defer { sqlite3_finalize(rows) }
            let tombstone = try statement("select 1 from edit_legacy_cleared where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
            defer { sqlite3_finalize(tombstone) }
            var changed = false
            while true {
                let status = sqlite3_step(rows)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw Failure.unavailable }
                let record = try decode(rows, at: 0)
                bind(tombstone, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
                guard sqlite3_bind_text(tombstone, 5, record.id, -1, transient) == SQLITE_OK else { throw Failure.unavailable }
                let tombstoneStatus = sqlite3_step(tombstone)
                guard tombstoneStatus == SQLITE_ROW || tombstoneStatus == SQLITE_DONE, sqlite3_reset(tombstone) == SQLITE_OK else { throw Failure.unavailable }
                sqlite3_clear_bindings(tombstone)
                if tombstoneStatus == SQLITE_DONE { changed = try insertRow(record, suppressDuplicate: false, verifyExisting: true) || changed }
            }
            let update = try statement("insert or replace into edit_metadata(key, value) values ('json_fingerprint', ?)")
            defer { sqlite3_finalize(update) }
            guard sqlite3_bind_text(update, 1, migration.fingerprint, -1, transient) == SQLITE_OK, sqlite3_step(update) == SQLITE_DONE,
                  try legacyFingerprint(legacy) == migration.fingerprint, try fileIdentity(migration.file.fileDescriptor) == migration.identity else { throw Failure.unavailable }
            return changed
        }
        try execute("delete from temp.edit_legacy_stage")
        return changed
    }

    func discardLegacyStage() { try? execute("delete from temp.edit_legacy_stage") }

    private func fileIdentity(_ descriptor: Int32) throws -> LocalEditLegacyParser.Identity {
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.unavailable }
        return .init(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }

    private func fingerprintFor(_ identity: LocalEditLegacyParser.Identity) -> String {
        "\(Int64(bitPattern: identity.device)):\(identity.inode):\(identity.size):\(identity.modifiedSeconds):\(identity.modifiedNanoseconds):\(identity.changedSeconds):\(identity.changedNanoseconds)"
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
        try transaction { try insertRow(record, suppressDuplicate: suppressDuplicate, verifyExisting: false) }
    }

    private func insertRow(_ record: MessageSavingRecord, suppressDuplicate: Bool, verifyExisting: Bool) throws -> Bool {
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
        if sqlite3_changes(db) != 0 { return true }
        if verifyExisting {
            let existing = try statement("select payload from edit_events where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
            defer { sqlite3_finalize(existing) }
            bind(existing, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
            guard sqlite3_bind_text(existing, 5, record.id, -1, transient) == SQLITE_OK, sqlite3_step(existing) == SQLITE_ROW, try decode(existing, at: 0) == record else { throw Failure.corrupt }
        }
        return false
    }

    func remove(id: String, account: Int64, peer: Int64, namespace: Int32, message: Int32) throws -> Bool {
        try transaction {
            let marker = try statement("insert or ignore into edit_legacy_cleared(account, peer, namespace, message, event_id) values (?, ?, ?, ?, ?)")
            defer { sqlite3_finalize(marker) }
            bind(marker, account: account, peer: peer, namespace: namespace, message: message)
            guard sqlite3_bind_text(marker, 5, id, -1, transient) == SQLITE_OK, sqlite3_step(marker) == SQLITE_DONE else { throw Failure.unavailable }
            let query = try statement("delete from edit_events where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
            defer { sqlite3_finalize(query) }
            bind(query, account: account, peer: peer, namespace: namespace, message: message)
            guard sqlite3_bind_text(query, 5, id, -1, transient) == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw Failure.unavailable }
            return sqlite3_changes(db) != 0
        }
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
