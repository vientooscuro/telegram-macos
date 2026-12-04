import Darwin
import Foundation
import SQLite3
import TelegramCore

final class LocalDeletedMessagesDatabase {
    private enum Failure: Error { case sqlite, corrupt }
    private var db: OpaquePointer?
    private(set) var identity = ""
    private let legacy: URL
    #if DEBUG
    var afterLegacyRead: (() throws -> Void)?
    #endif
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory: URL) throws {
        self.legacy = directory.appendingPathComponent("message-deleted-history-v1.json")
        let path = directory.appendingPathComponent("message-deleted-history-v2.sqlite3").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            db = nil
            throw Failure.sqlite
        }
        do {
            sqlite3_busy_timeout(db, 5000)
            try execute("pragma journal_mode = wal")
            try execute("pragma synchronous = full")
            try execute("create table if not exists records (account integer not null, peer integer not null, namespace integer not null, message integer not null, text blob not null, date integer not null, payload blob not null, media text, unique(account, peer, namespace, message, text))")
            try execute("create index if not exists records_peer on records(account, peer, date desc, message desc)")
            try execute("create table if not exists pending_media (account integer not null, peer integer not null, namespace integer not null, message integer not null, path text not null, primary key(account, peer, namespace, message))")
            try execute("create table if not exists metadata (key text primary key, value integer not null)")
            try execute("create table if not exists legacy_state (key text primary key, fingerprint text not null)")
            try execute("create table if not exists legacy_cleared (account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, primary key(account, peer, namespace, message, event_id))")
            try execute("create table if not exists local_events (account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, date integer not null, payload blob not null, media text, unique(account, peer, namespace, message, event_id))")
            try execute("insert or ignore into metadata(key, value) values ('event_rowid_highwater', 0)")
            try execute("update metadata set value = max(value, (select coalesce(max(rowid), 0) from local_events)) where key = 'event_rowid_highwater'")
            try execute("create index if not exists local_events_peer on local_events(account, peer, date desc, message desc)")
            try execute("create index if not exists local_events_message on local_events(account, peer, namespace, message)")
            try execute("create table if not exists archive_identity (key text primary key, value text not null)")
            try execute("create table if not exists archive_restore_applied (session_id text primary key, account integer not null)")
            try initializeIdentity()
            try upgradeEventOrdering()
            try execute("create index if not exists local_events_catalog_version on local_events(account, peer, namespace, message, event_time, source_rank)")
            try migrateEvents()
            _ = try refreshLegacy()
        } catch {
            if let db { sqlite3_close(db) }
            db = nil
            throw error
        }
    }

    deinit { if let db { sqlite3_close_v2(db) } }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.sqlite }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK, let result else { throw Failure.sqlite }
        return result
    }

    private func transaction<T>(_ action: () throws -> T) throws -> T {
        try execute("begin immediate")
        do {
            let result = try action()
            try execute("commit")
            return result
        } catch {
            try? execute("rollback")
            throw error
        }
    }

    private func bindKey(_ statement: OpaquePointer, account: Int64, peer: Int64, namespace: Int32, message: Int32) {
        sqlite3_bind_int64(statement, 1, account)
        sqlite3_bind_int64(statement, 2, peer)
        sqlite3_bind_int(statement, 3, namespace)
        sqlite3_bind_int(statement, 4, message)
    }

    private func bindText(_ value: String, to statement: OpaquePointer, at index: Int32) throws {
        guard sqlite3_bind_text(statement, index, value, -1, transient) == SQLITE_OK else { throw Failure.sqlite }
    }

    private func bindBlob(_ value: Data, to statement: OpaquePointer, at index: Int32) throws {
        guard value.count <= Int(Int32.max) else { throw Failure.sqlite }
        let result = value.isEmpty ? sqlite3_bind_zeroblob(statement, index, 0) : value.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient) }
        guard result == SQLITE_OK else { throw Failure.sqlite }
    }

    private func decode(_ statement: OpaquePointer, payload: Int32, media: Int32) throws -> MessageSavingRecord {
        let count = Int(sqlite3_column_bytes(statement, payload))
        guard count > 0, let bytes = sqlite3_column_blob(statement, payload) else { throw Failure.corrupt }
        let record = try JSONDecoder().decode(MessageSavingRecord.self, from: Data(bytes: bytes, count: count))
        guard sqlite3_column_type(statement, media) != SQLITE_NULL, let path = sqlite3_column_text(statement, media) else { return record }
        return record.withMediaPath(String(cString: path))
    }

    private func initializeIdentity() throws {
        let insert = try statement("insert or ignore into archive_identity(key, value) values ('database', ?)")
        defer { sqlite3_finalize(insert) }
        try bindText(UUID().uuidString, to: insert, at: 1)
        guard sqlite3_step(insert) == SQLITE_DONE else { throw Failure.sqlite }
        let lookup = try statement("select value from archive_identity where key = 'database'")
        defer { sqlite3_finalize(lookup) }
        guard sqlite3_step(lookup) == SQLITE_ROW, let value = sqlite3_column_text(lookup, 0) else { throw Failure.sqlite }
        identity = String(cString: value)
        guard !identity.isEmpty else { throw Failure.corrupt }
    }

    private func upgradeEventOrdering() throws {
        let query = try statement("pragma table_info(local_events)")
        var columns = Set<String>()
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW, let name = sqlite3_column_text(query, 1) else { sqlite3_finalize(query); throw Failure.sqlite }
            columns.insert(String(cString: name))
        }
        sqlite3_finalize(query)
        if columns.contains("event_time") && columns.contains("source_rank") { return }
        try transaction {
            if !columns.contains("event_time") { try execute("alter table local_events add column event_time integer not null default 0") }
            if !columns.contains("source_rank") { try execute("alter table local_events add column source_rank integer not null default 1") }
            let rows = try statement("select rowid, payload, media from local_events order by rowid")
            defer { sqlite3_finalize(rows) }
            let update = try statement("update local_events set event_time = ? where rowid = ?")
            defer { sqlite3_finalize(update) }
            while true {
                let result = sqlite3_step(rows)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw Failure.sqlite }
                let record = try decode(rows, payload: 1, media: 2)
                sqlite3_bind_int(update, 1, record.savedAt)
                sqlite3_bind_int64(update, 2, sqlite3_column_int64(rows, 0))
                guard sqlite3_step(update) == SQLITE_DONE, sqlite3_reset(update) == SQLITE_OK else { throw Failure.sqlite }
                sqlite3_clear_bindings(update)
            }
        }
    }

    private func migrateEvents() throws {
        let check = try statement("select value from metadata where key = 'events_migrated'")
        let status = sqlite3_step(check)
        sqlite3_finalize(check)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.sqlite }
        guard status == SQLITE_DONE else { return }
        try transaction {
            let query = try statement("select payload, media from records order by rowid")
            defer { sqlite3_finalize(query) }
            while true {
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw Failure.sqlite }
                _ = try insert(decode(query, payload: 0, media: 1), sourceRank: 1)
            }
            try execute("insert into metadata(key, value) values ('events_migrated', 1)")
        }
    }

    private func insert(_ input: MessageSavingRecord, sourceRank: Int32 = 2) throws -> Bool {
        let record: MessageSavingRecord
        if input.mediaPath == nil {
            let lookup = try statement("select media from local_events where account = ? and peer = ? and namespace = ? and message = ? and media is not null order by event_time desc, source_rank desc, rowid desc limit 1")
            bindKey(lookup, account: input.accountPeerId, peer: input.peerId, namespace: input.namespace, message: input.messageId)
            let status = sqlite3_step(lookup)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { sqlite3_finalize(lookup); throw Failure.sqlite }
            let path = status == SQLITE_ROW ? sqlite3_column_text(lookup, 0).map { String(cString: $0) } : nil
            sqlite3_finalize(lookup)
            record = path.map { input.withMediaPath($0) } ?? input
        } else {
            record = input
        }
        try execute("update metadata set value = value + 1 where key = 'event_rowid_highwater'")
        let query = try statement("insert or ignore into local_events(rowid, account, peer, namespace, message, event_id, date, payload, media, event_time, source_rank) values ((select value from metadata where key = 'event_rowid_highwater'), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(query) }
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        sqlite3_bind_int(query, 6, record.date)
        try bindBlob(JSONEncoder().encode(record), to: query, at: 7)
        if let path = record.mediaPath { try bindText(path, to: query, at: 8) } else { sqlite3_bind_null(query, 8) }
        sqlite3_bind_int(query, 9, record.savedAt)
        sqlite3_bind_int(query, 10, sourceRank)
        guard sqlite3_step(query) == SQLITE_DONE else { throw Failure.sqlite }
        if sqlite3_changes(db) != 0 { return true }
        guard let media = record.mediaPath else { return false }
        let update = try statement("update local_events set media = ? where account = ? and peer = ? and namespace = ? and message = ? and event_id = ? and media is null")
        defer { sqlite3_finalize(update) }
        try bindText(media, to: update, at: 1)
        sqlite3_bind_int64(update, 2, record.accountPeerId); sqlite3_bind_int64(update, 3, record.peerId)
        sqlite3_bind_int(update, 4, record.namespace); sqlite3_bind_int(update, 5, record.messageId)
        try bindText(record.id, to: update, at: 6)
        guard sqlite3_step(update) == SQLITE_DONE else { throw Failure.sqlite }
        return sqlite3_changes(db) != 0
    }

    private func legacyFingerprint() throws -> String {
        try fingerprint(legacy)
    }

    private func fingerprint(_ file: URL) throws -> String {
        var info = stat()
        let result = file.path.withCString { lstat($0, &info) }
        if result != 0 {
            guard errno == ENOENT else { throw Failure.sqlite }
            return "absent"
        }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    func dataVersion() throws -> Int32 {
        let query = try statement("pragma data_version")
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW else { throw Failure.sqlite }
        return sqlite3_column_int(query, 0)
    }

    func wasRestoreApplied(session: String, account: Int64) throws -> Bool {
        let query = try statement("select account from archive_restore_applied where session_id = ?")
        defer { sqlite3_finalize(query) }
        try bindText(session, to: query, at: 1)
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.sqlite }
        if status == SQLITE_DONE { return false }
        guard sqlite3_column_int64(query, 0) == account else { throw Failure.corrupt }
        return true
    }

    func restoreRecoveryStatus(session: String, account: Int64) throws -> Bool {
        var fresh: OpaquePointer?
        let path = legacy.deletingLastPathComponent().appendingPathComponent("message-deleted-history-v2.sqlite3").path
        guard sqlite3_open_v2(path, &fresh, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let fresh else {
            if let fresh { sqlite3_close_v2(fresh) }
            throw Failure.sqlite
        }
        defer { sqlite3_close_v2(fresh) }
        sqlite3_busy_timeout(fresh, 5000)
        guard sqlite3_exec(fresh, "begin", nil, nil, nil) == SQLITE_OK else { throw Failure.sqlite }
        do {
            var identityQuery: OpaquePointer?
            guard sqlite3_prepare_v2(fresh, "select value from archive_identity where key = 'database'", -1, &identityQuery, nil) == SQLITE_OK, let identityQuery else { throw Failure.sqlite }
            let identityStatus = sqlite3_step(identityQuery)
            let freshIdentity = identityStatus == SQLITE_ROW ? sqlite3_column_text(identityQuery, 0).map { String(cString: $0) } : nil
            sqlite3_finalize(identityQuery)
            guard freshIdentity == identity else { throw Failure.corrupt }
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(fresh, "select account from archive_restore_applied where session_id = ?", -1, &query, nil) == SQLITE_OK, let query else { throw Failure.sqlite }
            guard sqlite3_bind_text(query, 1, session, -1, transient) == SQLITE_OK else { sqlite3_finalize(query); throw Failure.sqlite }
            let status = sqlite3_step(query)
            let stored = status == SQLITE_ROW ? sqlite3_column_int64(query, 0) : nil
            sqlite3_finalize(query)
            guard status == SQLITE_ROW || status == SQLITE_DONE, stored == nil || stored == account else { throw Failure.corrupt }
            let result = stored != nil
            guard sqlite3_exec(fresh, "commit", nil, nil, nil) == SQLITE_OK else { throw Failure.sqlite }
            return result
        } catch {
            _ = sqlite3_exec(fresh, "rollback", nil, nil, nil)
            throw error
        }
    }

    func restoreFingerprints() throws -> (deleted: String, edits: String) {
        let deleted = try legacyFingerprint()
        let edits = try fingerprint(legacy.deletingLastPathComponent().appendingPathComponent("message-edit-history-v1.json"))
        let deletedState = try statement("select fingerprint from legacy_state where key = 'source'")
        guard sqlite3_step(deletedState) == SQLITE_ROW, let deletedValue = sqlite3_column_text(deletedState, 0) else { sqlite3_finalize(deletedState); throw Failure.sqlite }
        let storedDeleted = String(cString: deletedValue)
        sqlite3_finalize(deletedState)
        let editState = try statement("select value from edit_metadata where key = 'json_fingerprint'")
        guard sqlite3_step(editState) == SQLITE_ROW, let editValue = sqlite3_column_text(editState, 0) else { sqlite3_finalize(editState); throw Failure.sqlite }
        let storedEdits = String(cString: editValue)
        sqlite3_finalize(editState)
        guard storedDeleted == deleted, storedEdits == edits, try legacyFingerprint() == deleted,
              try fingerprint(legacy.deletingLastPathComponent().appendingPathComponent("message-edit-history-v1.json")) == edits else { throw Failure.sqlite }
        return (deleted, edits)
    }

    func preflightRestore(stageURL: URL, checkpoint: LocalDeletedMessagesJournal.RestoreCheckpoint, currentRevision: Int, currentConnection: UUID, mode: LocalDeletedMessagesJournal.RestoreMode, isPeerAllowed: (Int64) -> Bool, isAllowed: () -> Bool) throws {
        guard isAllowed() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
        guard checkpoint.revision == currentRevision, checkpoint.connection == currentConnection, checkpoint.databaseId == identity,
              try dataVersion() == checkpoint.dataVersion else { throw LocalDeletedMessagesJournal.RestoreError.changed }
        let fingerprints = try restoreFingerprints()
        guard fingerprints.deleted == checkpoint.deletedFingerprint, fingerprints.edits == checkpoint.editsFingerprint else { throw LocalDeletedMessagesJournal.RestoreError.changed }
        let attach = try statement("attach database ? as restore_stage")
        guard sqlite3_bind_text(attach, 1, stageURL.path, -1, transient) == SQLITE_OK, sqlite3_step(attach) == SQLITE_DONE else { sqlite3_finalize(attach); throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
        sqlite3_finalize(attach)
        defer { try? execute("detach database restore_stage") }
        let state = try statement("select account, complete, cancelled, selected, records_only from restore_stage.stage_state")
        guard sqlite3_step(state) == SQLITE_ROW, sqlite3_column_int64(state, 0) == checkpoint.account,
              sqlite3_column_int(state, 1) == 1, sqlite3_column_int(state, 2) == 0 else { sqlite3_finalize(state); throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
        let selected = sqlite3_column_int64(state, 3)
        let recordsOnly = sqlite3_column_int(state, 4)
        sqlite3_finalize(state)
        guard recordsOnly == 0 || recordsOnly == 1 else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
        if mode == .replace { try checkRestoreAccountAccess(checkpoint.account, isPeerAllowed: isPeerAllowed, isAllowed: isAllowed) }
        let records = try statement("select r.payload, a.missing from restore_stage.stage_records r left join restore_stage.stage_attachments a on a.source_name = r.attachment order by r.rowid")
        defer { sqlite3_finalize(records) }
        var count: Int64 = 0
        while true {
            guard isAllowed() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
            let status = sqlite3_step(records)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            let size = Int(sqlite3_column_bytes(records, 0))
            guard size > 0, size <= 1024 * 1024, let bytes = sqlite3_column_blob(records, 0) else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            let record = try JSONDecoder().decode(MessageSavingRecord.self, from: Data(bytes: bytes, count: size))
            guard record.accountPeerId == checkpoint.account else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            guard isPeerAllowed(record.peerId) else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
            let missing = sqlite3_column_type(records, 1) != SQLITE_NULL && sqlite3_column_int(records, 1) == 1
            if mode == .merge { try checkRestoreConflict(recordsOnly == 1 || missing ? record.withMediaPath(nil) : record) }
            count += 1
        }
        guard count == selected else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
        let final = try restoreFingerprints()
        guard final.deleted == checkpoint.deletedFingerprint, final.edits == checkpoint.editsFingerprint,
              try dataVersion() == checkpoint.dataVersion else { throw LocalDeletedMessagesJournal.RestoreError.changed }
    }

    func applyRestore(stageURL: URL, session: String, checkpoint: LocalDeletedMessagesJournal.RestoreCheckpoint, currentRevision: Int, currentConnection: UUID, mode: LocalDeletedMessagesJournal.RestoreMode, gate: LocalMessageRestoreAccessGate, verify: () throws -> Void, isPeerAllowed: (Int64) -> Bool, isAllowed: () -> Bool) throws -> LocalDeletedMessagesJournal.RestoreOutcome {
        let syncQuery = try statement("pragma fullfsync")
        guard sqlite3_step(syncQuery) == SQLITE_ROW else { sqlite3_finalize(syncQuery); throw Failure.sqlite }
        let previousFullSync = sqlite3_column_int(syncQuery, 0) != 0
        sqlite3_finalize(syncQuery)
        try execute("pragma fullfsync = on")
        defer { if !previousFullSync { try? execute("pragma fullfsync = off") } }
        let attach = try statement("attach database ? as restore_stage")
        guard sqlite3_bind_text(attach, 1, stageURL.path, -1, transient) == SQLITE_OK, sqlite3_step(attach) == SQLITE_DONE else { sqlite3_finalize(attach); throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
        sqlite3_finalize(attach)
        defer { try? execute("detach database restore_stage") }
        return try restoreTransaction(gate: gate) {
            let previous = try statement("select account from archive_restore_applied where session_id = ?")
            try bindText(session, to: previous, at: 1)
            let previousStatus = sqlite3_step(previous)
            let previousAccount = previousStatus == SQLITE_ROW ? sqlite3_column_int64(previous, 0) : nil
            sqlite3_finalize(previous)
            guard previousStatus == SQLITE_ROW || previousStatus == SQLITE_DONE else { throw Failure.sqlite }
            if let previousAccount {
                guard previousAccount == checkpoint.account else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                return .alreadyApplied
            }
            guard isAllowed() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
            guard checkpoint.revision == currentRevision, checkpoint.connection == currentConnection,
                  checkpoint.databaseId == identity, try dataVersion() == checkpoint.dataVersion else { throw LocalDeletedMessagesJournal.RestoreError.changed }
            let originalFingerprints: (deleted: String, edits: String)
            do { originalFingerprints = try restoreFingerprints() } catch { throw LocalDeletedMessagesJournal.RestoreError.changed }
            guard originalFingerprints.deleted == checkpoint.deletedFingerprint, originalFingerprints.edits == checkpoint.editsFingerprint else { throw LocalDeletedMessagesJournal.RestoreError.changed }
            let state = try statement("select account, complete, attachments_ready, selected, target_root, cancelled, records_only from restore_stage.stage_state")
            guard sqlite3_step(state) == SQLITE_ROW, sqlite3_column_int64(state, 0) == checkpoint.account,
                  sqlite3_column_int(state, 1) == 1, sqlite3_column_int(state, 2) == 1, sqlite3_column_int(state, 5) == 0 else { sqlite3_finalize(state); throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            let expected = sqlite3_column_int64(state, 3)
            let targetRoot = sqlite3_column_text(state, 4).map { String(cString: $0) }
            let recordsOnly = sqlite3_column_int(state, 6)
            sqlite3_finalize(state)
            guard expected >= 0, recordsOnly == 0 || recordsOnly == 1 else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            try verify()
            if mode == .replace {
                try checkRestoreAccountAccess(checkpoint.account, isPeerAllowed: isPeerAllowed, isAllowed: isAllowed)
                try clearRestoreAccount(checkpoint.account)
            }
            let records = try statement("select r.payload, r.attachment, a.target_name, a.copied, r.synthetic, a.missing from restore_stage.stage_records r left join restore_stage.stage_attachments a on a.source_name = r.attachment order by r.rowid")
            defer { sqlite3_finalize(records) }
            var count: Int64 = 0
            while true {
                guard isAllowed() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
                let result = sqlite3_step(records)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                let length = Int(sqlite3_column_bytes(records, 0))
                guard length > 0, length <= 1024 * 1024, let data = sqlite3_column_blob(records, 0) else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                var record = try JSONDecoder().decode(MessageSavingRecord.self, from: Data(bytes: data, count: length))
                guard record.accountPeerId == checkpoint.account else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                guard isPeerAllowed(record.peerId) else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
                var missingAttachment: String?
                if sqlite3_column_type(records, 1) != SQLITE_NULL {
                    if recordsOnly == 1 || (sqlite3_column_type(records, 5) != SQLITE_NULL && sqlite3_column_int(records, 5) == 1) {
                        guard let name = sqlite3_column_text(records, 1) else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                        missingAttachment = String(cString: name)
                        record = record.withMediaPath(nil)
                    } else {
                        guard sqlite3_column_type(records, 5) != SQLITE_NULL, sqlite3_column_int(records, 5) == 0, sqlite3_column_int(records, 3) == 1, let targetRoot, let name = sqlite3_column_text(records, 2) else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                        let fileName = String(cString: name)
                        guard fileName.hasPrefix("restore-"), !fileName.contains("/"), !fileName.contains("\\"), !fileName.isEmpty else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                        record = record.withMediaPath(URL(fileURLWithPath: targetRoot, isDirectory: true).appendingPathComponent(fileName).path)
                    }
                } else if record.mediaPath != nil {
                    throw LocalDeletedMessagesJournal.RestoreError.invalidStage
                }
                let existed = try mode == .merge && restoreRecordExists(record)
                if mode == .merge { try checkRestoreConflict(record) }
                if record.kind == .deleted {
                    _ = try insert(record)
                } else if record.kind == .edited {
                    try insertRestoreEdit(record)
                } else {
                    throw LocalDeletedMessagesJournal.RestoreError.invalidStage
                }
                let synthetic = sqlite3_column_int(records, 4)
                guard synthetic == 0 || synthetic == 1 else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
                if synthetic == 1 && !existed { try markSynthetic(record) }
                if synthetic == 0 && existed { try markConfirmed(record) }
                if let missingAttachment, try existingMediaPath(record) == nil { try markMissingAttachment(record, name: missingAttachment) }
                count += 1
            }
            guard count == expected else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            guard isAllowed() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
            try verify()
            let finalFingerprints: (deleted: String, edits: String)
            do { finalFingerprints = try restoreFingerprints() } catch { throw LocalDeletedMessagesJournal.RestoreError.changed }
            guard finalFingerprints.deleted == checkpoint.deletedFingerprint, finalFingerprints.edits == checkpoint.editsFingerprint,
                  try dataVersion() == checkpoint.dataVersion else { throw LocalDeletedMessagesJournal.RestoreError.changed }
            let marker = try statement("insert into archive_restore_applied(session_id, account) values (?, ?)")
            defer { sqlite3_finalize(marker) }
            try bindText(session, to: marker, at: 1)
            sqlite3_bind_int64(marker, 2, checkpoint.account)
            guard sqlite3_step(marker) == SQLITE_DONE else { throw Failure.sqlite }
            return .applied
        }
    }

    private func checkRestoreConflict(_ record: MessageSavingRecord) throws {
        let sql: String
        if record.kind == .deleted {
            sql = "select payload, media from local_events where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?"
        } else if record.kind == .edited {
            sql = "select payload, null from edit_events where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?"
        } else {
            throw LocalDeletedMessagesJournal.RestoreError.invalidStage
        }
        let query = try statement(sql)
        defer { sqlite3_finalize(query) }
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.sqlite }
        if status == SQLITE_ROW {
            let existing = try decode(query, payload: 0, media: 1)
            guard try comparableRecord(existing) == comparableRecord(record) else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            if record.mediaPath != nil && (existing.mediaPath != nil || record.kind == .edited) {
                throw LocalDeletedMessagesJournal.RestoreError.invalidStage
            }
        }
    }

    private func comparableRecord(_ record: MessageSavingRecord) throws -> Data {
        let encoded = try JSONEncoder().encode(record.withMediaPath(nil))
        guard var fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { throw Failure.corrupt }
        fields.removeValue(forKey: "isSyntheticText")
        return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }

    private func restoreRecordExists(_ record: MessageSavingRecord) throws -> Bool {
        let table = record.kind == .deleted ? "local_events" : "edit_events"
        let query = try statement("select 1 from \(table) where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        defer { sqlite3_finalize(query) }
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.sqlite }
        return status == SQLITE_ROW
    }

    private func restoreTransaction<T>(gate: LocalMessageRestoreAccessGate, _ action: () throws -> T) throws -> T {
        try execute("begin immediate")
        do {
            let result = try action()
            try gate.commit { try execute("commit") }
            return result
        } catch {
            try? execute("rollback")
            throw error
        }
    }

    private func checkRestoreAccountAccess(_ account: Int64, isPeerAllowed: (Int64) -> Bool, isAllowed: () -> Bool) throws {
        for table in ["local_events", "records", "pending_media", "edit_events"] {
            let query = try statement("select distinct peer from \(table) where account = ?")
            defer { sqlite3_finalize(query) }
            sqlite3_bind_int64(query, 1, account)
            while true {
                guard isAllowed() else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw Failure.sqlite }
                guard isPeerAllowed(sqlite3_column_int64(query, 0)) else { throw LocalDeletedMessagesJournal.RestoreError.accessChanged }
            }
        }
    }

    private func clearRestoreAccount(_ account: Int64) throws {
        for sql in [
            "insert or ignore into legacy_cleared(account, peer, namespace, message, event_id) select account, peer, namespace, message, event_id from local_events where account = ?",
            "insert or ignore into edit_legacy_cleared(account, peer, namespace, message, event_id) select account, peer, namespace, message, event_id from edit_events where account = ?",
            "delete from local_events where account = ?",
            "delete from records where account = ?",
            "delete from pending_media where account = ?",
            "delete from edit_events where account = ?"
        ] {
            let query = try statement(sql)
            sqlite3_bind_int64(query, 1, account)
            let result = sqlite3_step(query)
            sqlite3_finalize(query)
            guard result == SQLITE_DONE else { throw Failure.sqlite }
        }
    }

    private func insertRestoreEdit(_ record: MessageSavingRecord) throws {
        let query = try statement("insert or ignore into edit_events(account, peer, namespace, message, event_id, payload) values (?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(query) }
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        try bindBlob(JSONEncoder().encode(record), to: query, at: 6)
        guard sqlite3_step(query) == SQLITE_DONE else { throw Failure.sqlite }
    }

    private struct PayloadMetadata: Decodable {
        let isSyntheticText: Bool?
        let missingAttachmentName: String?
    }

    private func existingMediaPath(_ record: MessageSavingRecord) throws -> String? {
        let table = record.kind == .deleted ? "local_events" : "edit_events"
        let media = record.kind == .deleted ? "media" : "null"
        let query = try statement("select payload, \(media) from \(table) where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        defer { sqlite3_finalize(query) }
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        guard sqlite3_step(query) == SQLITE_ROW else { throw Failure.corrupt }
        return try decode(query, payload: 0, media: 1).mediaPath
    }

    private func payloadMetadata(_ record: MessageSavingRecord) throws -> PayloadMetadata {
        let table = record.kind == .deleted ? "local_events" : "edit_events"
        let query = try statement("select payload from \(table) where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        defer { sqlite3_finalize(query) }
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        guard sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) else { throw Failure.corrupt }
        let count = Int(sqlite3_column_bytes(query, 0))
        guard count > 0, count <= 1024 * 1024 else { throw Failure.corrupt }
        return try JSONDecoder().decode(PayloadMetadata.self, from: Data(bytes: bytes, count: count))
    }

    func isSyntheticText(_ record: MessageSavingRecord) throws -> Bool {
        try payloadMetadata(record).isSyntheticText == true
    }

    func missingAttachmentName(_ record: MessageSavingRecord) throws -> String? {
        try payloadMetadata(record).missingAttachmentName
    }

    private func markSynthetic(_ record: MessageSavingRecord) throws {
        guard try !isSyntheticText(record) else { return }
        try addPayloadProperty(record, name: "isSyntheticText", value: Data("true".utf8))
    }

    private func markConfirmed(_ record: MessageSavingRecord) throws {
        guard try isSyntheticText(record) else { return }
        let table = record.kind == .deleted ? "local_events" : "edit_events"
        let query = try statement("select payload from \(table) where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        guard sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) else { sqlite3_finalize(query); throw Failure.corrupt }
        let count = Int(sqlite3_column_bytes(query, 0))
        guard count > 0, count <= 1024 * 1024 else { sqlite3_finalize(query); throw Failure.corrupt }
        let data = Data(bytes: bytes, count: count)
        sqlite3_finalize(query)
        guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.corrupt }
        fields.removeValue(forKey: "isSyntheticText")
        let payload = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        let update = try statement("update \(table) set payload = ? where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        defer { sqlite3_finalize(update) }
        try bindBlob(payload, to: update, at: 1)
        sqlite3_bind_int64(update, 2, record.accountPeerId)
        sqlite3_bind_int64(update, 3, record.peerId)
        sqlite3_bind_int(update, 4, record.namespace)
        sqlite3_bind_int(update, 5, record.messageId)
        try bindText(record.id, to: update, at: 6)
        guard sqlite3_step(update) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.sqlite }
    }

    private func markMissingAttachment(_ record: MessageSavingRecord, name: String) throws {
        if let existing = try missingAttachmentName(record) {
            guard existing == name else { throw LocalDeletedMessagesJournal.RestoreError.invalidStage }
            return
        }
        try addPayloadProperty(record, name: "missingAttachmentName", value: JSONEncoder().encode(name))
    }

    private func addPayloadProperty(_ record: MessageSavingRecord, name: String, value: Data) throws {
        let table = record.kind == .deleted ? "local_events" : "edit_events"
        let query = try statement("select payload from \(table) where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        bindKey(query, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
        try bindText(record.id, to: query, at: 5)
        guard sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) else { sqlite3_finalize(query); throw Failure.corrupt }
        let count = Int(sqlite3_column_bytes(query, 0))
        guard count > 0, count <= 1024 * 1024 else { sqlite3_finalize(query); throw Failure.corrupt }
        var payload = Data(bytes: bytes, count: count)
        sqlite3_finalize(query)
        guard payload.last == 0x7d else { throw Failure.corrupt }
        payload.removeLast()
        payload.append(contentsOf: ",\"\(name)\":".utf8)
        payload.append(value)
        payload.append(0x7d)
        guard payload.count <= 1024 * 1024 else { throw Failure.corrupt }
        let update = try statement("update \(table) set payload = ? where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
        defer { sqlite3_finalize(update) }
        try bindBlob(payload, to: update, at: 1)
        sqlite3_bind_int64(update, 2, record.accountPeerId)
        sqlite3_bind_int64(update, 3, record.peerId)
        sqlite3_bind_int(update, 4, record.namespace)
        sqlite3_bind_int(update, 5, record.messageId)
        try bindText(record.id, to: update, at: 6)
        guard sqlite3_step(update) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.sqlite }
    }

    func refreshLegacy() throws -> Bool {
        let fingerprint = try legacyFingerprint()
        let previous = try statement("select fingerprint from legacy_state where key = 'source'")
        let status = sqlite3_step(previous)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { sqlite3_finalize(previous); throw Failure.sqlite }
        let stored = status == SQLITE_ROW ? sqlite3_column_text(previous, 0).map { String(cString: $0) } : nil
        sqlite3_finalize(previous)
        guard stored != fingerprint else { return false }
        let saved: [MessageSavingRecord]
        if fingerprint == "absent" {
            saved = []
        } else {
            saved = try JSONDecoder().decode([MessageSavingRecord].self, from: Data(contentsOf: legacy)).filter { $0.kind == .deleted }
        }
        #if DEBUG
        try afterLegacyRead?()
        #endif
        guard try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
        return try transaction {
            guard try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
            var changed = false
            let cleared = try statement("select 1 from legacy_cleared where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
            defer { sqlite3_finalize(cleared) }
            for record in saved {
                bindKey(cleared, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
                try bindText(record.id, to: cleared, at: 5)
                let status = sqlite3_step(cleared)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.sqlite }
                guard sqlite3_reset(cleared) == SQLITE_OK else { throw Failure.sqlite }
                sqlite3_clear_bindings(cleared)
                if status == SQLITE_DONE { changed = try insert(record, sourceRank: 0) || changed }
            }
            let update = try statement("insert or replace into legacy_state(key, fingerprint) values ('source', ?)")
            defer { sqlite3_finalize(update) }
            try bindText(fingerprint, to: update, at: 1)
            guard sqlite3_step(update) == SQLITE_DONE, try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
            return changed
        }
    }

    func append(_ record: MessageSavingRecord) throws -> Bool {
        try transaction {
            let pending = try statement("select path from pending_media where account = ? and peer = ? and namespace = ? and message = ?")
            bindKey(pending, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
            let result = sqlite3_step(pending)
            guard result == SQLITE_ROW || result == SQLITE_DONE else { sqlite3_finalize(pending); throw Failure.sqlite }
            let path = result == SQLITE_ROW ? sqlite3_column_text(pending, 0).map { String(cString: $0) } : nil
            sqlite3_finalize(pending)
            let resolved = record.mediaPath ?? path
            let changed = try insert(resolved.map { record.withMediaPath($0) } ?? record)
            let delete = try statement("delete from pending_media where account = ? and peer = ? and namespace = ? and message = ?")
            defer { sqlite3_finalize(delete) }
            bindKey(delete, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
            guard sqlite3_step(delete) == SQLITE_DONE else { throw Failure.sqlite }
            return changed
        }
    }

    func clear(account: Int64, peers: Set<Int64>?, through: Int64? = nil) throws {
        if let peers, peers.isEmpty { return }
        _ = try refreshLegacy()
        let fingerprint = try legacyFingerprint()
        try transaction {
            guard try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
            let source = try statement("select fingerprint from legacy_state where key = 'source'")
            let sourceStatus = sqlite3_step(source)
            let sourceFingerprint = sourceStatus == SQLITE_ROW ? sqlite3_column_text(source, 0).map { String(cString: $0) } : nil
            sqlite3_finalize(source)
            guard sourceStatus == SQLITE_ROW, sourceFingerprint == fingerprint else { throw Failure.sqlite }
            let scopes: [Int64?] = peers.map { $0.map(Optional.some) } ?? [nil]
            for peer in scopes {
                let filter = peer == nil ? "account = ?" : "account = ? and peer = ?"
                let eventFilter = through == nil ? filter : "\(filter) and rowid <= ?"
                let tombstones = try statement("insert or ignore into legacy_cleared(account, peer, namespace, message, event_id) select account, peer, namespace, message, event_id from local_events where \(eventFilter)")
                sqlite3_bind_int64(tombstones, 1, account)
                if let peer { sqlite3_bind_int64(tombstones, 2, peer) }
                if let through { sqlite3_bind_int64(tombstones, peer == nil ? 2 : 3, through) }
                let saved = sqlite3_step(tombstones)
                sqlite3_finalize(tombstones)
                guard saved == SQLITE_DONE else { throw Failure.sqlite }
                if through != nil {
                    let records = try statement("select rowid, payload, media from records where \(filter)")
                    sqlite3_bind_int64(records, 1, account)
                    if let peer { sqlite3_bind_int64(records, 2, peer) }
                    defer { sqlite3_finalize(records) }
                    let isCleared = try statement("select 1 from legacy_cleared where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
                    defer { sqlite3_finalize(isCleared) }
                    var recordIds: [Int64] = []
                    while true {
                        let result = sqlite3_step(records)
                        if result == SQLITE_DONE { break }
                        guard result == SQLITE_ROW else { throw Failure.sqlite }
                        let record = try decode(records, payload: 1, media: 2)
                        bindKey(isCleared, account: record.accountPeerId, peer: record.peerId, namespace: record.namespace, message: record.messageId)
                        try bindText(record.id, to: isCleared, at: 5)
                        let match = sqlite3_step(isCleared)
                        guard match == SQLITE_ROW || match == SQLITE_DONE, sqlite3_reset(isCleared) == SQLITE_OK else { throw Failure.sqlite }
                        sqlite3_clear_bindings(isCleared)
                        if match == SQLITE_ROW {
                            recordIds.append(sqlite3_column_int64(records, 0))
                        }
                    }
                    let removeRecord = try statement("delete from records where rowid = ?")
                    defer { sqlite3_finalize(removeRecord) }
                    for recordId in recordIds {
                        sqlite3_bind_int64(removeRecord, 1, recordId)
                        guard sqlite3_step(removeRecord) == SQLITE_DONE, sqlite3_reset(removeRecord) == SQLITE_OK else { throw Failure.sqlite }
                        sqlite3_clear_bindings(removeRecord)
                    }
                }
                let tables = through == nil ? ["local_events", "records", "pending_media"] : ["local_events"]
                for table in tables {
                    let query = try statement("delete from \(table) where \(table == "local_events" ? eventFilter : filter)")
                    sqlite3_bind_int64(query, 1, account)
                    if let peer { sqlite3_bind_int64(query, 2, peer) }
                    if table == "local_events", let through { sqlite3_bind_int64(query, peer == nil ? 2 : 3, through) }
                    let result = sqlite3_step(query)
                    sqlite3_finalize(query)
                    guard result == SQLITE_DONE else { throw Failure.sqlite }
                }
            }
            guard try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
        }
    }

    func remove(account: Int64, peer: Int64, namespace: Int32, message: Int32, eventId: String) throws {
        _ = try refreshLegacy()
        let fingerprint = try legacyFingerprint()
        try transaction {
            let source = try statement("select fingerprint from legacy_state where key = 'source'")
            let sourceStatus = sqlite3_step(source)
            let sourceFingerprint = sourceStatus == SQLITE_ROW ? sqlite3_column_text(source, 0).map { String(cString: $0) } : nil
            sqlite3_finalize(source)
            guard sourceStatus == SQLITE_ROW, sourceFingerprint == fingerprint, try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
            let marker = try statement("insert or ignore into legacy_cleared(account, peer, namespace, message, event_id) values (?, ?, ?, ?, ?)")
            bindKey(marker, account: account, peer: peer, namespace: namespace, message: message)
            try bindText(eventId, to: marker, at: 5)
            let marked = sqlite3_step(marker)
            sqlite3_finalize(marker)
            guard marked == SQLITE_DONE else { throw Failure.sqlite }
            let events = try statement("delete from local_events where account = ? and peer = ? and namespace = ? and message = ? and event_id = ?")
            bindKey(events, account: account, peer: peer, namespace: namespace, message: message)
            try bindText(eventId, to: events, at: 5)
            let removed = sqlite3_step(events)
            sqlite3_finalize(events)
            guard removed == SQLITE_DONE else { throw Failure.sqlite }
            let rows = try statement("select rowid, payload, media from records where account = ? and peer = ? and namespace = ? and message = ?")
            defer { sqlite3_finalize(rows) }
            bindKey(rows, account: account, peer: peer, namespace: namespace, message: message)
            var ids: [Int64] = []
            while true {
                let result = sqlite3_step(rows)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw Failure.sqlite }
                if try decode(rows, payload: 1, media: 2).id == eventId { ids.append(sqlite3_column_int64(rows, 0)) }
            }
            let deletion = try statement("delete from records where rowid = ?")
            defer { sqlite3_finalize(deletion) }
            for id in ids {
                sqlite3_bind_int64(deletion, 1, id)
                guard sqlite3_step(deletion) == SQLITE_DONE, sqlite3_reset(deletion) == SQLITE_OK else { throw Failure.sqlite }
                sqlite3_clear_bindings(deletion)
            }
            guard try legacyFingerprint() == fingerprint else { throw Failure.sqlite }
        }
    }

    func updateMediaPath(account: Int64, peer: Int64, namespace: Int32, message: Int32, path: String) throws -> Bool {
        try transaction {
            let query = try statement("update local_events set media = ? where account = ? and peer = ? and namespace = ? and message = ? and (media is null or media != ?)")
            defer { sqlite3_finalize(query) }
            try bindText(path, to: query, at: 1)
            sqlite3_bind_int64(query, 2, account); sqlite3_bind_int64(query, 3, peer)
            sqlite3_bind_int(query, 4, namespace); sqlite3_bind_int(query, 5, message)
            try bindText(path, to: query, at: 6)
            guard sqlite3_step(query) == SQLITE_DONE else { throw Failure.sqlite }
            let changed = sqlite3_changes(db) != 0
            if !changed {
                let exists = try statement("select 1 from local_events where account = ? and peer = ? and namespace = ? and message = ? limit 1")
                bindKey(exists, account: account, peer: peer, namespace: namespace, message: message)
                let status = sqlite3_step(exists)
                sqlite3_finalize(exists)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.sqlite }
                if status == SQLITE_DONE {
                    let pending = try statement("insert or replace into pending_media(account, peer, namespace, message, path) values (?, ?, ?, ?, ?)")
                    defer { sqlite3_finalize(pending) }
                    bindKey(pending, account: account, peer: peer, namespace: namespace, message: message)
                    try bindText(path, to: pending, at: 5)
                    guard sqlite3_step(pending) == SQLITE_DONE else { throw Failure.sqlite }
                }
            }
            return changed
        }
    }

    func catalogPage(account: Int64, after cursor: Int64, through: Int64?, limit: Int) throws -> LocalDeletedMessagesJournal.CatalogPage {
        let upper: Int64
        if let through {
            upper = through
        } else {
            let maximum = try statement("select coalesce(max(rowid), 0) from local_events")
            guard sqlite3_step(maximum) == SQLITE_ROW else { sqlite3_finalize(maximum); throw Failure.sqlite }
            upper = sqlite3_column_int64(maximum, 0)
            sqlite3_finalize(maximum)
        }
        let query = try statement("select r.rowid, r.payload, r.media, case when r.account = ? then r.rowid = (select newer.rowid from local_events newer where newer.account = r.account and newer.peer = r.peer and newer.namespace = r.namespace and newer.message = r.message and newer.rowid <= ? order by newer.event_time desc, newer.source_rank desc, newer.rowid desc limit 1) else 0 end from local_events r where r.rowid > ? and r.rowid <= ? order by r.rowid limit ?")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account)
        sqlite3_bind_int64(query, 2, upper)
        sqlite3_bind_int64(query, 3, cursor)
        sqlite3_bind_int64(query, 4, upper)
        sqlite3_bind_int(query, 5, Int32(limit))
        var records: [MessageSavingRecord] = []
        var count = 0
        var last: Int64?
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE { return .init(records: records, nextCursor: count == limit ? last : nil, through: upper, databaseId: identity) }
            guard result == SQLITE_ROW else { throw Failure.sqlite }
            count += 1
            last = sqlite3_column_int64(query, 0)
            if sqlite3_column_int(query, 3) != 0 { records.append(try decode(query, payload: 1, media: 2)) }
        }
    }

    func backupPage(account: Int64, after cursor: Int64, through: Int64?, limit: Int) throws -> LocalDeletedMessagesJournal.Page {
        let upper: Int64
        if let through {
            upper = through
        } else {
            let maximum = try statement("select coalesce(max(rowid), 0) from local_events where account = ?")
            sqlite3_bind_int64(maximum, 1, account)
            guard sqlite3_step(maximum) == SQLITE_ROW else { sqlite3_finalize(maximum); throw Failure.sqlite }
            upper = sqlite3_column_int64(maximum, 0)
            sqlite3_finalize(maximum)
        }
        let query = try statement("select rowid, payload, media, event_time, source_rank from local_events where account = ? and rowid > ? and rowid <= ? order by rowid limit ?")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account)
        sqlite3_bind_int64(query, 2, cursor)
        sqlite3_bind_int64(query, 3, upper)
        sqlite3_bind_int(query, 4, Int32(limit))
        var records: [MessageSavingRecord] = []
        var sequences: [Int64] = []
        var eventTimes: [Int32] = []
        var sourceRanks: [Int32] = []
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE {
                return .init(records: records, nextCursor: records.count == limit ? sequences.last : nil, through: upper, databaseId: identity, sequences: sequences, eventTimes: eventTimes, sourceRanks: sourceRanks)
            }
            guard result == SQLITE_ROW else { throw Failure.sqlite }
            sequences.append(sqlite3_column_int64(query, 0))
            records.append(try decode(query, payload: 1, media: 2))
            eventTimes.append(sqlite3_column_int(query, 3))
            sourceRanks.append(sqlite3_column_int(query, 4))
        }
    }

    func displayPage(account: Int64, peer: Int64, after cursor: LocalDeletedMessagesJournal.DisplayCursor?, through: Int64?, limit: Int) throws -> LocalDeletedMessagesJournal.DisplayPage {
        guard cursor == nil || through != nil else { throw Failure.sqlite }
        let upper: Int64
        if let through {
            upper = through
        } else {
            let maximum = try statement("select coalesce(max(rowid), 0) from local_events where account = ? and peer = ?")
            sqlite3_bind_int64(maximum, 1, account)
            sqlite3_bind_int64(maximum, 2, peer)
            guard sqlite3_step(maximum) == SQLITE_ROW else { sqlite3_finalize(maximum); throw Failure.sqlite }
            upper = sqlite3_column_int64(maximum, 0)
            sqlite3_finalize(maximum)
        }
        let query = try statement("select r.rowid, r.payload, r.media, r.date, r.message, r.namespace from local_events r where r.account = ? and r.peer = ? and r.rowid <= ? and (? = 0 or (r.date, r.message, r.namespace, r.rowid) < (?, ?, ?, ?)) and not exists (select 1 from local_events newer where newer.account = r.account and newer.peer = r.peer and newer.namespace = r.namespace and newer.message = r.message and newer.rowid <= ? and (newer.event_time > r.event_time or (newer.event_time = r.event_time and newer.source_rank > r.source_rank) or (newer.event_time = r.event_time and newer.source_rank = r.source_rank and newer.rowid > r.rowid))) order by r.date desc, r.message desc, r.namespace desc, r.rowid desc limit ?")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account)
        sqlite3_bind_int64(query, 2, peer)
        sqlite3_bind_int64(query, 3, upper)
        sqlite3_bind_int(query, 4, cursor == nil ? 0 : 1)
        sqlite3_bind_int(query, 5, cursor?.date ?? 0)
        sqlite3_bind_int(query, 6, cursor?.message ?? 0)
        sqlite3_bind_int(query, 7, cursor?.namespace ?? 0)
        sqlite3_bind_int64(query, 8, cursor?.sequence ?? 0)
        sqlite3_bind_int64(query, 9, upper)
        sqlite3_bind_int(query, 10, Int32(limit))
        var records: [MessageSavingRecord] = []
        var last: LocalDeletedMessagesJournal.DisplayCursor?
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE { return .init(records: records, nextCursor: records.count == limit ? last : nil, through: upper, databaseId: identity) }
            guard result == SQLITE_ROW else { throw Failure.sqlite }
            last = .init(date: sqlite3_column_int(query, 3), message: sqlite3_column_int(query, 4), namespace: sqlite3_column_int(query, 5), sequence: sqlite3_column_int64(query, 0))
            records.append(try decode(query, payload: 1, media: 2))
        }
    }

    func preview(account: Int64, peer: Int64, limit: Int) throws -> [MessageSavingRecord] {
        let query = try statement("select r.payload, r.media from local_events r where r.account = ? and r.peer = ? and not exists (select 1 from local_events newer where newer.account = r.account and newer.peer = r.peer and newer.namespace = r.namespace and newer.message = r.message and (newer.event_time > r.event_time or (newer.event_time = r.event_time and newer.source_rank > r.source_rank) or (newer.event_time = r.event_time and newer.source_rank = r.source_rank and newer.rowid > r.rowid))) order by r.date desc, r.message desc, r.rowid desc limit ?")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account); sqlite3_bind_int64(query, 2, peer); sqlite3_bind_int(query, 3, Int32(limit))
        var records: [MessageSavingRecord] = []
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE { return records }
            guard result == SQLITE_ROW else { throw Failure.sqlite }
            records.append(try decode(query, payload: 0, media: 1))
        }
    }

    func page(account: Int64, peer: Int64, after cursor: Int64, through: Int64? = nil, limit: Int) throws -> LocalDeletedMessagesJournal.Page {
        let upperBound: Int64
        if let through {
            upperBound = through
        } else {
            let maximum = try statement("select coalesce(max(rowid), 0) from local_events where account = ? and peer = ?")
            sqlite3_bind_int64(maximum, 1, account); sqlite3_bind_int64(maximum, 2, peer)
            guard sqlite3_step(maximum) == SQLITE_ROW else { sqlite3_finalize(maximum); throw Failure.sqlite }
            upperBound = sqlite3_column_int64(maximum, 0)
            sqlite3_finalize(maximum)
        }
        let query = try statement("select r.rowid, r.payload, r.media, r.event_time, r.source_rank from local_events r where r.account = ? and r.peer = ? and r.rowid > ? and r.rowid <= ? and not exists (select 1 from local_events newer where newer.account = r.account and newer.peer = r.peer and newer.namespace = r.namespace and newer.message = r.message and newer.rowid <= ? and (newer.event_time > r.event_time or (newer.event_time = r.event_time and newer.source_rank > r.source_rank) or (newer.event_time = r.event_time and newer.source_rank = r.source_rank and newer.rowid > r.rowid))) order by r.rowid limit ?")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, account); sqlite3_bind_int64(query, 2, peer); sqlite3_bind_int64(query, 3, cursor)
        sqlite3_bind_int64(query, 4, upperBound); sqlite3_bind_int64(query, 5, upperBound); sqlite3_bind_int(query, 6, Int32(limit))
        var records: [MessageSavingRecord] = []
        var sequences: [Int64] = []
        var eventTimes: [Int32] = []
        var sourceRanks: [Int32] = []
        var last: Int64?
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE { return .init(records: records, nextCursor: records.count == limit ? last : nil, through: upperBound, databaseId: identity, sequences: sequences, eventTimes: eventTimes, sourceRanks: sourceRanks) }
            guard result == SQLITE_ROW else { throw Failure.sqlite }
            let sequence = sqlite3_column_int64(query, 0)
            let record = try decode(query, payload: 1, media: 2)
            last = sequence
            sequences.append(sequence)
            eventTimes.append(sqlite3_column_int(query, 3))
            sourceRanks.append(sqlite3_column_int(query, 4))
            records.append(record)
        }
    }
}
