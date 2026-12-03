import Darwin
import Foundation
import SQLite3
import TelegramCore

public final class LocalMessageRestoreStage {
    public enum Failure: Error {
        case invalidSource, sourceChanged, invalidPage, invalidRecord, duplicateRecord, alreadyComplete, incomplete, accessChanged, attachmentUnavailable, storage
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
            try execute("create table stage_state (account integer not null, identity blob not null, next_offset integer not null, cursor_state integer not null, complete integer not null, selected integer not null, other_accounts integer not null, source_root text, target_root text, source_directory_id text, target_directory_id text, attachments_ready integer not null default 0)")
            try execute("create table stage_attachments (source_name text primary key, target_name text not null unique, copied integer not null default 0, source_stamp text, target_stamp text)")
            try execute("create table stage_abandoned (target_name text primary key)")
            let statement = try prepare("insert into stage_state(account, identity, next_offset, cursor_state, complete, selected, other_accounts) values (?, ?, 0, 0, 0, 0, 0)")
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

    public init(reopening directory: URL, source: FileHandle) throws {
        let currentIdentity = try Self.identity(source.fileDescriptor)
        var handle: OpaquePointer?
        let path = directory.appendingPathComponent("stage.sqlite3").path
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw Failure.storage
        }
        var keep = false
        defer { if !keep { sqlite3_close_v2(handle) } }
        sqlite3_extended_result_codes(handle, 1)
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "select account, identity, next_offset, cursor_state, complete, selected, other_accounts from stage_state", -1, &query, nil) == SQLITE_OK, let query else { throw Failure.storage }
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW, let blob = sqlite3_column_blob(query, 1) else { throw Failure.storage }
        let blobCount = Int(sqlite3_column_bytes(query, 1))
        guard blobCount > 0, blobCount <= 4096, let savedIdentity = try? JSONDecoder().decode(SourceIdentity.self, from: Data(bytes: blob, count: blobCount)) else { throw Failure.storage }
        guard savedIdentity == currentIdentity else { throw Failure.sourceChanged }
        let offset = sqlite3_column_int64(query, 2)
        guard let state = CursorState(rawValue: sqlite3_column_int(query, 3)) else { throw Failure.storage }
        let completeValue = sqlite3_column_int(query, 4)
        let selected = sqlite3_column_int64(query, 5)
        let other = sqlite3_column_int64(query, 6)
        guard (completeValue == 0 || completeValue == 1), offset >= 0, offset <= savedIdentity.size,
              (completeValue == 1) == (offset == savedIdentity.size),
              completeValue == 0 || state == .trailing, selected >= 0, other >= 0 else { throw Failure.storage }
        self.source = source
        self.sourceIdentity = currentIdentity
        self.account = sqlite3_column_int64(query, 0)
        self.directory = directory
        self.db = handle
        self.nextOffset = offset
        self.cursorState = state
        self.complete = completeValue == 1
        self.selected = selected
        self.otherAccounts = other
        keep = true
    }

    deinit { if let db { sqlite3_close_v2(db) } }

    public var isComplete: Bool { queue.sync { complete } }

    public var attachmentsReady: Bool {
        queue.sync {
            guard let query = try? prepare("select attachments_ready from stage_state") else { return false }
            defer { sqlite3_finalize(query) }
            return sqlite3_step(query) == SQLITE_ROW && sqlite3_column_int(query, 0) == 1
        }
    }

    public func append(_ page: Page) throws -> Counts {
        try queue.sync {
            guard !complete else { throw Failure.alreadyComplete }
            guard page.identity == sourceIdentity, page.fromOffset == nextOffset, page.fromState == cursorState,
                  page.nextOffset > page.fromOffset, page.nextOffset <= sourceIdentity.size,
                  page.nextOffset - page.fromOffset <= 4 * 1024 * 1024,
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

    public func prepareAttachments(from sourceDirectory: URL?, to targetDirectory: URL, isAllowed: () -> Bool) throws -> Int {
        try queue.sync {
            guard complete else { throw Failure.incomplete }
            try execute("update stage_state set attachments_ready = 0")
            guard isAllowed() else { throw Failure.accessChanged }
            guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
            let check = try prepare("select 1 from stage_records where attachment is not null limit 1")
            let checkStatus = sqlite3_step(check)
            sqlite3_finalize(check)
            guard checkStatus == SQLITE_ROW || checkStatus == SQLITE_DONE else { throw Failure.storage }
            let hasAttachments = checkStatus == SQLITE_ROW
            if !hasAttachments {
                try execute("update stage_state set attachments_ready = 1")
                return 0
            }
            guard let sourceDirectory else { throw Failure.attachmentUnavailable }
            let sourceRoot = sourceDirectory.standardizedFileURL.path
            let targetRoot = targetDirectory.standardizedFileURL.path
            let sourceFD = open(sourceRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard sourceFD >= 0 else { throw Failure.attachmentUnavailable }
            defer { close(sourceFD) }
            let targetFD = open(targetRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard targetFD >= 0 else { throw Failure.storage }
            defer { close(targetFD) }
            let sourceID = try Self.directoryIdentity(sourceFD)
            let targetID = try Self.directoryIdentity(targetFD)
            try recordRoots(sourceRoot: sourceRoot, targetRoot: targetRoot, sourceID: sourceID, targetID: targetID)
            try prepareMappings(isAllowed: isAllowed)
            var cursor = ""
            var count = 0
            while true {
                guard isAllowed() else { throw Failure.accessChanged }
                let query = try prepare("select source_name, target_name, copied, source_stamp, target_stamp from stage_attachments where source_name > ? order by source_name limit 128")
                guard sqlite3_bind_text(query, 1, cursor, -1, transient) == SQLITE_OK else { sqlite3_finalize(query); throw Failure.storage }
                var rows: [(String, String, Bool, String?, String?)] = []
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, let sourceName = sqlite3_column_text(query, 0), let targetName = sqlite3_column_text(query, 1) else { sqlite3_finalize(query); throw Failure.storage }
                    rows.append((String(cString: sourceName), String(cString: targetName), sqlite3_column_int(query, 2) != 0, sqlite3_column_text(query, 3).map { String(cString: $0) }, sqlite3_column_text(query, 4).map { String(cString: $0) }))
                }
                sqlite3_finalize(query)
                if rows.isEmpty { break }
                for (sourceName, storedTarget, copied, storedSourceStamp, storedTargetStamp) in rows {
                    guard isAllowed() else { throw Failure.accessChanged }
                    let input = openat(sourceFD, sourceName, O_RDONLY | O_NOFOLLOW)
                    guard input >= 0 else { throw Failure.attachmentUnavailable }
                    defer { close(input) }
                    let sourceStamp = try Self.fileStamp(input)
                    if copied {
                        guard storedSourceStamp == sourceStamp else { throw Failure.sourceChanged }
                        let existing = openat(targetFD, storedTarget, O_RDONLY | O_NOFOLLOW)
                        guard existing >= 0 else { throw Failure.attachmentUnavailable }
                        let targetStamp: String
                        do { targetStamp = try Self.fileStamp(existing) } catch { close(existing); throw error }
                        close(existing)
                        guard storedTargetStamp == targetStamp else { throw Failure.sourceChanged }
                    } else {
                        let (targetName, output) = try createTarget(in: targetFD, sourceName: sourceName, initialName: storedTarget)
                        defer { close(output) }
                        try Self.copy(from: input, to: output, isAllowed: isAllowed)
                        guard try Self.fileStamp(input) == sourceStamp else { throw Failure.sourceChanged }
                        guard fsync(output) == 0 else { throw Failure.storage }
                        let targetStamp = try Self.fileStamp(output)
                        let update = try prepare("update stage_attachments set copied = 1, source_stamp = ?, target_stamp = ? where source_name = ? and target_name = ?")
                        defer { sqlite3_finalize(update) }
                        guard sqlite3_bind_text(update, 1, sourceStamp, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(update, 2, targetStamp, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(update, 3, sourceName, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(update, 4, targetName, -1, transient) == SQLITE_OK,
                              sqlite3_step(update) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.storage }
                    }
                    cursor = sourceName
                    count += 1
                }
            }
            guard isAllowed() else { throw Failure.accessChanged }
            guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
            try execute("update stage_state set attachments_ready = 1")
            return count
        }
    }

    public func validatePrepared(isAllowed: () -> Bool) throws {
        try queue.sync { try validatePreparedLocked(isAllowed: isAllowed) }
    }

    func withVerifiedStage<T>(isAllowed: @escaping () -> Bool, _ body: (URL, Int64, String, () throws -> Void) throws -> T) throws -> T {
        try queue.sync {
            try validatePreparedLocked(isAllowed: isAllowed)
            let session = directory.lastPathComponent
            guard session.hasPrefix("message-restore-"), UUID(uuidString: String(session.dropFirst("message-restore-".count))) != nil else { throw Failure.storage }
            return try body(directory.appendingPathComponent("stage.sqlite3"), account, session, { try self.validatePreparedLocked(isAllowed: isAllowed) })
        }
    }

    private func validatePreparedLocked(isAllowed: () -> Bool) throws {
        guard complete else { throw Failure.incomplete }
        guard isAllowed() else { throw Failure.accessChanged }
        guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
        let state = try prepare("select attachments_ready, source_root, target_root, source_directory_id, target_directory_id from stage_state")
        guard sqlite3_step(state) == SQLITE_ROW, sqlite3_column_int(state, 0) == 1 else { sqlite3_finalize(state); throw Failure.incomplete }
        let values = (1...4).map { sqlite3_column_text(state, Int32($0)).map { String(cString: $0) } }
        sqlite3_finalize(state)
        let count = try prepare("select count(*) from stage_records where attachment is not null")
        guard sqlite3_step(count) == SQLITE_ROW else { sqlite3_finalize(count); throw Failure.storage }
        let hasAttachments = sqlite3_column_int64(count, 0) > 0
        sqlite3_finalize(count)
        guard hasAttachments else { return }
        guard let sourceRoot = values[0], let targetRoot = values[1], let sourceID = values[2], let targetID = values[3] else { throw Failure.storage }
        let sourceFD = open(sourceRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw Failure.attachmentUnavailable }
        defer { close(sourceFD) }
        let targetFD = open(targetRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard targetFD >= 0 else { throw Failure.attachmentUnavailable }
        defer { close(targetFD) }
        guard try Self.directoryIdentity(sourceFD) == sourceID, try Self.directoryIdentity(targetFD) == targetID else { throw Failure.sourceChanged }
        let missing = try prepare("select 1 from stage_records r left join stage_attachments a on a.source_name = r.attachment where r.attachment is not null and (a.source_name is null or a.copied != 1) limit 1")
        let missingStatus = sqlite3_step(missing)
        sqlite3_finalize(missing)
        guard missingStatus == SQLITE_DONE else { throw Failure.incomplete }
        let query = try prepare("select source_name, target_name, source_stamp, target_stamp from stage_attachments where copied = 1")
        defer { sqlite3_finalize(query) }
        while true {
            guard isAllowed() else { throw Failure.accessChanged }
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW, let sourceName = sqlite3_column_text(query, 0), let targetName = sqlite3_column_text(query, 1), let sourceStamp = sqlite3_column_text(query, 2), let targetStamp = sqlite3_column_text(query, 3) else { throw Failure.storage }
            let input = openat(sourceFD, String(cString: sourceName), O_RDONLY | O_NOFOLLOW)
            guard input >= 0 else { throw Failure.attachmentUnavailable }
            let output = openat(targetFD, String(cString: targetName), O_RDONLY | O_NOFOLLOW)
            if output < 0 { close(input); throw Failure.attachmentUnavailable }
            let currentSource: String
            let currentTarget: String
            do {
                currentSource = try Self.fileStamp(input)
                currentTarget = try Self.fileStamp(output)
            } catch {
                close(input)
                close(output)
                throw error
            }
            close(input)
            close(output)
            guard currentSource == String(cString: sourceStamp), currentTarget == String(cString: targetStamp) else { throw Failure.sourceChanged }
        }
        guard isAllowed() else { throw Failure.accessChanged }
        guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
    }

    private func recordRoots(sourceRoot: String, targetRoot: String, sourceID: String, targetID: String) throws {
        let query = try prepare("select source_root, target_root, source_directory_id, target_directory_id from stage_state")
        guard sqlite3_step(query) == SQLITE_ROW else { sqlite3_finalize(query); throw Failure.storage }
        let stored = (0..<4).map { sqlite3_column_text(query, Int32($0)).map { String(cString: $0) } }
        sqlite3_finalize(query)
        if stored.allSatisfy({ $0 == nil }) {
            let update = try prepare("update stage_state set source_root = ?, target_root = ?, source_directory_id = ?, target_directory_id = ?")
            defer { sqlite3_finalize(update) }
            for (index, value) in [sourceRoot, targetRoot, sourceID, targetID].enumerated() {
                guard sqlite3_bind_text(update, Int32(index + 1), value, -1, transient) == SQLITE_OK else { throw Failure.storage }
            }
            guard sqlite3_step(update) == SQLITE_DONE else { throw Failure.storage }
        } else {
            guard stored == [sourceRoot, targetRoot, sourceID, targetID] else { throw Failure.sourceChanged }
        }
    }

    private func prepareMappings(isAllowed: () -> Bool) throws {
        try execute("begin immediate")
        do {
            let query = try prepare("select distinct attachment from stage_records where attachment is not null order by attachment")
            defer { sqlite3_finalize(query) }
            let insert = try prepare("insert or ignore into stage_attachments(source_name, target_name) values (?, ?)")
            defer { sqlite3_finalize(insert) }
            while true {
                guard isAllowed() else { throw Failure.accessChanged }
                let status = sqlite3_step(query)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let sourceName = sqlite3_column_text(query, 0) else { throw Failure.storage }
                let name = String(cString: sourceName)
                guard sqlite3_bind_text(insert, 1, name, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, Self.targetName(name), -1, transient) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE, sqlite3_reset(insert) == SQLITE_OK else { throw Failure.storage }
                sqlite3_clear_bindings(insert)
            }
            try execute("commit")
        } catch {
            try? execute("rollback")
            throw error
        }
    }

    private func createTarget(in directoryFD: Int32, sourceName: String, initialName: String) throws -> (String, Int32) {
        var candidate = initialName
        for _ in 0..<4 {
            let output = openat(directoryFD, candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            if output >= 0 { return (candidate, output) }
            guard errno == EEXIST else { throw Failure.storage }
            let replacement = Self.targetName(sourceName)
            try execute("begin immediate")
            do {
                let abandon = try prepare("insert or ignore into stage_abandoned(target_name) values (?)")
                defer { sqlite3_finalize(abandon) }
                guard sqlite3_bind_text(abandon, 1, candidate, -1, transient) == SQLITE_OK, sqlite3_step(abandon) == SQLITE_DONE else { throw Failure.storage }
                let update = try prepare("update stage_attachments set target_name = ? where source_name = ? and target_name = ? and copied = 0")
                defer { sqlite3_finalize(update) }
                guard sqlite3_bind_text(update, 1, replacement, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(update, 2, sourceName, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(update, 3, candidate, -1, transient) == SQLITE_OK,
                      sqlite3_step(update) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.storage }
                try execute("commit")
            } catch {
                try? execute("rollback")
                throw error
            }
            candidate = replacement
        }
        throw Failure.storage
    }

    private static func targetName(_ sourceName: String) -> String {
        let suffix = URL(fileURLWithPath: sourceName).pathExtension
        let safeSuffix = !suffix.isEmpty && suffix.utf8.count <= 16 && suffix.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        return "restore-\(UUID().uuidString)" + (safeSuffix ? ".\(suffix)" : "")
    }

    private static func directoryIdentity(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { throw Failure.storage }
        return "\(info.st_dev):\(info.st_ino)"
    }

    private static func fileStamp(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.attachmentUnavailable }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    private static func copy(from source: Int32, to target: Int32, isAllowed: () -> Bool) throws {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            guard isAllowed() else { throw Failure.accessChanged }
            let count = read(source, &buffer, buffer.count)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.storage
            }
            var offset = 0
            while offset < count {
                let written = buffer.withUnsafeBytes { write(target, $0.baseAddress!.advanced(by: offset), count - offset) }
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Failure.storage
                }
                guard written > 0 else { throw Failure.storage }
                offset += written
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
