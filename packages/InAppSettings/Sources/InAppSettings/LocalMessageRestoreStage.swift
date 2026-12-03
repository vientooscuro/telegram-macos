import Darwin
import Foundation
import SQLite3
import TelegramCore

public final class LocalMessageRestoreStage {
    public enum Failure: Error {
        case invalidSource, sourceChanged, invalidPage, invalidRecord, duplicateRecord, alreadyComplete, storage
    }

    public enum CursorState: Int32, Codable {
        case start, firstRecordOrEnd, record, afterRecord, trailing
    }

    public struct SourceIdentity: Codable, Equatable {
        public let device: UInt64
        public let inode: UInt64
        public let size: Int64
        public let modifiedSeconds: Int64
        public let modifiedNanoseconds: Int64
        public let changedSeconds: Int64
        public let changedNanoseconds: Int64

        public init(device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64) {
            self.device = device
            self.inode = inode
            self.size = size
            self.modifiedSeconds = modifiedSeconds
            self.modifiedNanoseconds = modifiedNanoseconds
            self.changedSeconds = changedSeconds
            self.changedNanoseconds = changedNanoseconds
        }
    }

    public struct Page {
        public let identity: SourceIdentity
        public let fromOffset: Int64
        public let nextOffset: Int64
        public let fromState: CursorState
        public let nextState: CursorState
        public let complete: Bool
        public let records: [MessageSavingRecord]

        public init(identity: SourceIdentity, fromOffset: Int64, nextOffset: Int64, fromState: CursorState, nextState: CursorState, complete: Bool, records: [MessageSavingRecord]) {
            self.identity = identity
            self.fromOffset = fromOffset
            self.nextOffset = nextOffset
            self.fromState = fromState
            self.nextState = nextState
            self.complete = complete
            self.records = records
        }
    }

    public struct Counts {
        public let selected: Int64
        public let otherAccounts: Int64
    }

    public let sourceIdentity: SourceIdentity
    public let account: Int64
    public let directory: URL
    private let source: FileHandle
    private let queue = DispatchQueue(label: "Telegram.LocalMessageRestoreStage", qos: .utility)
    private var db: OpaquePointer?
    private var nextOffset: Int64 = 0
    private var cursorState: CursorState = .start
    private var selected: Int64 = 0
    private var otherAccounts: Int64 = 0
    private var complete = false
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(directory parent: URL, account: Int64, source: FileHandle) throws {
        self.source = source
        self.account = account
        self.sourceIdentity = try Self.identity(source.fileDescriptor)
        self.directory = parent.appendingPathComponent("message-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let path = self.directory.appendingPathComponent("stage.sqlite3").path
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw Failure.storage }
            sqlite3_extended_result_codes(db, 1)
            try execute("pragma journal_mode = delete")
            try execute("pragma synchronous = full")
            try execute("create table stage_records (account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, kind text not null, payload blob not null, attachment text, unique(account, peer, namespace, message, event_id, kind))")
            try execute("create table stage_state (account integer not null, identity blob not null, next_offset integer not null, cursor_state integer not null, complete integer not null, selected integer not null, other_accounts integer not null)")
            let statement = try prepare("insert into stage_state values (?, ?, 0, 0, 0, 0, 0)")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, account)
            let identity = try JSONEncoder().encode(sourceIdentity)
            guard identity.withUnsafeBytes({ sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw Failure.storage }
        } catch {
            if let db { sqlite3_close_v2(db) }
            db = nil
            try? FileManager.default.removeItem(at: self.directory)
            throw error
        }
    }

    deinit { if let db { sqlite3_close_v2(db) } }

    public var isComplete: Bool { queue.sync { complete } }

    public func append(_ page: Page) throws -> Counts {
        try queue.sync {
            guard !complete else { throw Failure.alreadyComplete }
            guard page.identity == sourceIdentity, page.fromOffset == nextOffset, page.fromState == cursorState,
                  page.nextOffset > page.fromOffset, page.nextOffset <= sourceIdentity.size,
                  page.records.count <= 256, page.complete == (page.nextOffset == sourceIdentity.size),
                  !page.complete || page.nextState == .trailing,
                  (page.nextState != .start && page.nextState != .firstRecordOrEnd) || page.records.isEmpty else { throw Failure.invalidPage }
            guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
            try execute("begin immediate")
            do {
                let insert = try prepare("insert into stage_records(account, peer, namespace, message, event_id, kind, payload, attachment) values (?, ?, ?, ?, ?, ?, ?, ?)")
                defer { sqlite3_finalize(insert) }
                var pageSelected: Int64 = 0
                var pageOther: Int64 = 0
                for record in page.records {
                    guard Self.valid(record) else { throw Failure.invalidRecord }
                    if record.accountPeerId != account {
                        pageOther += 1
                        continue
                    }
                    sqlite3_bind_int64(insert, 1, record.accountPeerId)
                    sqlite3_bind_int64(insert, 2, record.peerId)
                    sqlite3_bind_int(insert, 3, record.namespace)
                    sqlite3_bind_int(insert, 4, record.messageId)
                    guard sqlite3_bind_text(insert, 5, record.id, -1, transient) == SQLITE_OK,
                          sqlite3_bind_text(insert, 6, record.kind.rawValue, -1, transient) == SQLITE_OK else { throw Failure.storage }
                    let payload = try JSONEncoder().encode(record)
                    guard payload.count <= 1024 * 1024,
                          payload.withUnsafeBytes({ sqlite3_bind_blob(insert, 7, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK else { throw Failure.invalidRecord }
                    if let name = record.mediaPath {
                        guard sqlite3_bind_text(insert, 8, name, -1, transient) == SQLITE_OK else { throw Failure.storage }
                    } else {
                        sqlite3_bind_null(insert, 8)
                    }
                    let status = sqlite3_step(insert)
                    if status == SQLITE_CONSTRAINT | (8 << 8) { throw Failure.duplicateRecord }
                    guard status == SQLITE_DONE, sqlite3_reset(insert) == SQLITE_OK else { throw Failure.storage }
                    sqlite3_clear_bindings(insert)
                    pageSelected += 1
                }
                let update = try prepare("update stage_state set next_offset = ?, cursor_state = ?, complete = ?, selected = selected + ?, other_accounts = other_accounts + ?")
                defer { sqlite3_finalize(update) }
                sqlite3_bind_int64(update, 1, page.nextOffset)
                sqlite3_bind_int(update, 2, page.nextState.rawValue)
                sqlite3_bind_int(update, 3, page.complete ? 1 : 0)
                sqlite3_bind_int64(update, 4, pageSelected)
                sqlite3_bind_int64(update, 5, pageOther)
                guard sqlite3_step(update) == SQLITE_DONE else { throw Failure.storage }
                guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
                try execute("commit")
                nextOffset = page.nextOffset
                cursorState = page.nextState
                complete = page.complete
                selected += pageSelected
                otherAccounts += pageOther
                return .init(selected: selected, otherAccounts: otherAccounts)
            } catch {
                try? execute("rollback")
                throw error
            }
        }
    }

    private static func identity(_ fd: Int32) throws -> SourceIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0, info.st_size <= 8 * 1024 * 1024 * 1024 else { throw Failure.invalidSource }
        return .init(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }

    private static func valid(_ record: MessageSavingRecord) -> Bool {
        guard !record.id.isEmpty, record.id.utf8.count <= 1024, !record.id.utf8.contains(0),
              record.text.utf8.count <= 128 * 1024, record.authorName.utf8.count <= 4096 else { return false }
        guard let name = record.mediaPath else { return true }
        return !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 && name.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 32 && scalar.value != 127 && scalar.value != 47 && scalar.value != 92
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.storage }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure.storage }
        return statement
    }
}
