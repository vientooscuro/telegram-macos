import Darwin
import Foundation
import SQLite3
import TelegramCore

public final class LocalMessageRestoreStage {
    public enum Failure: Error {
        case invalidSource, sourceChanged, invalidPage, invalidRecord, duplicateRecord, alreadyComplete, cancelled, incomplete, accessChanged, attachmentUnavailable, capacity, differentVolumes, busy, storage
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
        public let syntheticText: [Bool]

        public init(identity: SourceIdentity, fromOffset: Int64, nextOffset: Int64, fromState: CursorState, nextState: CursorState, complete: Bool, records: [MessageSavingRecord], syntheticText: [Bool]? = nil) {
            self.identity = identity
            self.fromOffset = fromOffset
            self.nextOffset = nextOffset
            self.fromState = fromState
            self.nextState = nextState
            self.complete = complete
            self.records = records
            self.syntheticText = syntheticText ?? Array(repeating: false, count: records.count)
        }
    }

    public struct Counts {
        public let selected: Int64
        public let otherAccounts: Int64
    }

    public struct Progress {
        public let identity: SourceIdentity
        public let offset: Int64
        public let continuation: CursorState
        public let complete: Bool
        public let counts: Counts
    }

    public struct AttachmentLimits {
        public let maximumFileBytes: Int64
        public let maximumTotalBytes: Int64
        public let minimumFreeBytes: Int64

        public init(maximumFileBytes: Int64 = 8 * 1024 * 1024 * 1024, maximumTotalBytes: Int64 = 128 * 1024 * 1024 * 1024, minimumFreeBytes: Int64 = 512 * 1024 * 1024) {
            self.maximumFileBytes = maximumFileBytes
            self.maximumTotalBytes = maximumTotalBytes
            self.minimumFreeBytes = minimumFreeBytes
        }
    }

    public let sourceIdentity: SourceIdentity
    public let account: Int64
    public let directory: URL
    private let source: FileHandle
    private let queue = DispatchQueue(label: "Telegram.LocalMessageRestoreStage", qos: .utility)
    private var db: OpaquePointer?
    private var lifecycleLock: Int32 = -1
    private var nextOffset: Int64 = 0
    private var cursorState: CursorState = .start
    private var selected: Int64 = 0
    private var otherAccounts: Int64 = 0
    private var complete = false
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    #if DEBUG
    static var beforeStageLock: ((URL) -> Void)?
    #endif

    public init(directory parent: URL, account: Int64, source: FileHandle) throws {
        self.source = source
        self.account = account
        self.sourceIdentity = try Self.identity(source.fileDescriptor)
        self.directory = parent.appendingPathComponent("message-restore-\(UUID().uuidString)", isDirectory: true)
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else { throw Failure.storage }
        defer { close(parentFD) }
        guard flock(parentFD, LOCK_EX) == 0 else { throw Failure.storage }
        defer { flock(parentFD, LOCK_UN) }
        guard mkdir(self.directory.path, S_IRWXU) == 0 else { throw Failure.storage }
        do {
            guard fcntl(parentFD, F_FULLFSYNC) == 0 else { throw Failure.storage }
            #if DEBUG
            Self.beforeStageLock?(self.directory)
            #endif
            lifecycleLock = try Self.acquireLock(in: self.directory)
            guard flock(parentFD, LOCK_UN) == 0 else { throw Failure.storage }
            try Self.writeMarker("stage.owner", in: self.directory)
            let path = self.directory.appendingPathComponent("stage.sqlite3").path
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw Failure.storage }
            sqlite3_extended_result_codes(db, 1)
            try execute("pragma journal_mode = delete")
            try execute("pragma synchronous = full")
            try execute("pragma fullfsync = on")
            try execute("begin immediate")
            try execute("create table stage_records (account integer not null, peer integer not null, namespace integer not null, message integer not null, event_id text not null, kind text not null, payload blob not null, attachment text, synthetic integer not null default 0, unique(account, peer, namespace, message, event_id, kind))")
            try execute("create index stage_peer_order on stage_records(peer)")
            try execute("create table stage_state (account integer not null, identity blob not null, next_offset integer not null, cursor_state integer not null, complete integer not null, selected integer not null, other_accounts integer not null, source_root text, target_root text, source_directory_id text, target_directory_id text, attachments_ready integer not null default 0, cancelled integer not null default 0, records_only integer not null default 0)")
            try execute("create table stage_attachments (source_name text primary key, target_name text not null unique, temp_name text not null unique, staged integer not null default 0, copied integer not null default 0, source_stamp text, temp_identity text, temp_content_stamp text, target_stamp text, missing integer not null default -1)")
            try execute("create table stage_abandoned (target_name text primary key)")
            let identity = try JSONEncoder().encode(sourceIdentity)
            let statement = try prepare("insert into stage_state(account, identity, next_offset, cursor_state, complete, selected, other_accounts) values (?, ?, 0, 0, 0, 0, 0)")
            sqlite3_bind_int64(statement, 1, account)
            guard identity.withUnsafeBytes({ sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { sqlite3_finalize(statement); throw Failure.storage }
            sqlite3_finalize(statement)
            try execute("commit")
            try Self.writeMarker("stage.ready", in: self.directory)
        } catch {
            if let db { sqlite3_close_v2(db) }
            db = nil
            if lifecycleLock >= 0 { close(lifecycleLock); lifecycleLock = -1 }
            throw error
        }
    }

    public init(reopening directory: URL, source: FileHandle) throws {
        let currentIdentity = try Self.identity(source.fileDescriptor)
        let parentFD = open(directory.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else { throw Failure.storage }
        defer { close(parentFD) }
        guard flock(parentFD, LOCK_EX) == 0 else { throw Failure.storage }
        defer { flock(parentFD, LOCK_UN) }
        let lock = try Self.acquireLock(in: directory)
        guard flock(parentFD, LOCK_UN) == 0 else { close(lock); throw Failure.storage }
        var keepLock = false
        defer { if !keepLock { close(lock) } }
        guard try Self.markerValid("stage.owner", in: directory), try Self.markerValid("stage.ready", in: directory) else { throw Failure.storage }
        var handle: OpaquePointer?
        let path = directory.appendingPathComponent("stage.sqlite3").path
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw Failure.storage
        }
        var keep = false
        defer { if !keep { sqlite3_close_v2(handle) } }
        sqlite3_extended_result_codes(handle, 1)
        guard sqlite3_exec(handle, "pragma fullfsync = on", nil, nil, nil) == SQLITE_OK else { throw Failure.storage }
        var columns: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "pragma table_info(stage_records)", -1, &columns, nil) == SQLITE_OK, let columns else { throw Failure.storage }
        var hasSynthetic = false
        while sqlite3_step(columns) == SQLITE_ROW {
            if let name = sqlite3_column_text(columns, 1), String(cString: name) == "synthetic" { hasSynthetic = true }
        }
        sqlite3_finalize(columns)
        if !hasSynthetic, sqlite3_exec(handle, "alter table stage_records add column synthetic integer not null default 0", nil, nil, nil) != SQLITE_OK { throw Failure.storage }
        if sqlite3_table_column_metadata(handle, nil, "stage_state", "records_only", nil, nil, nil, nil, nil) != SQLITE_OK,
           sqlite3_exec(handle, "alter table stage_state add column records_only integer not null default 0", nil, nil, nil) != SQLITE_OK { throw Failure.storage }
        if sqlite3_table_column_metadata(handle, nil, "stage_attachments", "missing", nil, nil, nil, nil, nil) != SQLITE_OK,
           sqlite3_exec(handle, "alter table stage_attachments add column missing integer not null default -1", nil, nil, nil) != SQLITE_OK { throw Failure.storage }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "select account, identity, next_offset, cursor_state, complete, selected, other_accounts, cancelled from stage_state", -1, &query, nil) == SQLITE_OK, let query else { throw Failure.storage }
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
        guard sqlite3_column_int(query, 7) == 0 else { throw Failure.cancelled }
        guard (completeValue == 0 || completeValue == 1), offset >= 0, offset <= savedIdentity.size,
              (completeValue == 1) == (offset == savedIdentity.size),
              completeValue == 0 || state == .trailing, selected >= 0, other >= 0 else { throw Failure.storage }
        self.source = source
        self.sourceIdentity = currentIdentity
        self.account = sqlite3_column_int64(query, 0)
        self.directory = directory
        self.db = handle
        self.lifecycleLock = lock
        self.nextOffset = offset
        self.cursorState = state
        self.complete = completeValue == 1
        self.selected = selected
        self.otherAccounts = other
        keep = true
        keepLock = true
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
        if lifecycleLock >= 0 { close(lifecycleLock) }
    }

    public func releaseForRecovery() throws {
        try queue.sync {
            if let db {
                guard sqlite3_close(db) == SQLITE_OK else { throw Failure.storage }
                self.db = nil
            }
            if lifecycleLock >= 0 {
                guard flock(lifecycleLock, LOCK_UN) == 0 else { throw Failure.storage }
                close(lifecycleLock)
                lifecycleLock = -1
            }
        }
    }

    public var isComplete: Bool {
        queue.sync {
            guard db != nil else { return false }
            guard let query = try? prepare("select complete from stage_state") else { return false }
            defer { sqlite3_finalize(query) }
            return sqlite3_step(query) == SQLITE_ROW && sqlite3_column_int(query, 0) == 1
        }
    }

    public func progress(source requestedSource: FileHandle) throws -> Progress {
        try queue.sync {
            try withStageLock {
                try reloadState()
                guard try Self.identity(source.fileDescriptor) == sourceIdentity, try Self.identity(requestedSource.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
                return Progress(identity: sourceIdentity, offset: nextOffset, continuation: cursorState, complete: complete, counts: Counts(selected: selected, otherAccounts: otherAccounts))
            }
        }
    }

    public func selectedPeers(after: Int64?, limit: Int = 256) throws -> [Int64] {
        try queue.sync {
            try withStageLock {
                try reloadState()
                guard complete, limit > 0, limit <= 1024 else { throw Failure.incomplete }
                guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
                let query = try prepare(after == nil ? "select distinct peer from stage_records order by peer limit ?" : "select distinct peer from stage_records where peer > ? order by peer limit ?")
                defer { sqlite3_finalize(query) }
                if let after { sqlite3_bind_int64(query, 1, after) }
                sqlite3_bind_int(query, after == nil ? 1 : 2, Int32(limit))
                var peers: [Int64] = []
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { return peers }
                    guard status == SQLITE_ROW else { throw Failure.storage }
                    peers.append(sqlite3_column_int64(query, 0))
                }
            }
        }
    }

    public var attachmentsReady: Bool {
        queue.sync {
            guard db != nil else { return false }
            guard let query = try? prepare("select attachments_ready from stage_state") else { return false }
            defer { sqlite3_finalize(query) }
            return sqlite3_step(query) == SQLITE_ROW && sqlite3_column_int(query, 0) == 1
        }
    }

    public func containsAttachments() throws -> Bool {
        try queue.sync {
            try withStageLock {
                try reloadState()
                guard complete else { throw Failure.incomplete }
                let query = try prepare("select 1 from stage_records where attachment is not null limit 1")
                defer { sqlite3_finalize(query) }
                let status = sqlite3_step(query)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.storage }
                return status == SQLITE_ROW
            }
        }
    }

    public func prepareRecordsOnly(isAllowed: () -> Bool) throws {
        try queue.sync {
            try withStageLock {
                try reloadState()
                guard complete else { throw Failure.incomplete }
                guard isAllowed() else { throw Failure.accessChanged }
                guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
                let query = try prepare("select 1 from stage_attachments limit 1")
                let status = sqlite3_step(query)
                sqlite3_finalize(query)
                guard status == SQLITE_DONE else { throw Failure.storage }
                try execute("update stage_state set records_only = 1, attachments_ready = 1")
            }
        }
    }

    public func append(_ page: Page) throws -> Counts {
        try queue.sync {
          try withStageLock {
            try reloadState()
            guard !complete else { throw Failure.alreadyComplete }
            guard page.identity == sourceIdentity, page.fromOffset == nextOffset, page.fromState == cursorState,
                  page.nextOffset > page.fromOffset, page.nextOffset <= sourceIdentity.size,
                  page.nextOffset - page.fromOffset <= 4 * 1024 * 1024,
                  page.records.count <= 256, page.syntheticText.count == page.records.count, page.complete == (page.nextOffset == sourceIdentity.size),
                  !page.complete || page.nextState == .trailing,
                  (page.nextState != .start && page.nextState != .firstRecordOrEnd) || page.records.isEmpty else { throw Failure.invalidPage }
            guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
            try execute("begin immediate")
            do {
                let insert = try prepare("insert into stage_records(account, peer, namespace, message, event_id, kind, payload, attachment, synthetic) values (?, ?, ?, ?, ?, ?, ?, ?, ?)")
                defer { sqlite3_finalize(insert) }
                var pageSelected: Int64 = 0
                var pageOther: Int64 = 0
                for (index, record) in page.records.enumerated() {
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
                    sqlite3_bind_int(insert, 9, page.syntheticText[index] ? 1 : 0)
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
    }

    public func inspectAttachments(from sourceDirectory: URL?, to targetDirectory: URL, limits: AttachmentLimits = .init(), isAllowed: () -> Bool) throws {
        try queue.sync {
            try withStageLock {
                try reloadState()
                guard complete else { throw Failure.incomplete }
                guard isAllowed() else { throw Failure.accessChanged }
                guard limits.maximumFileBytes >= 0, limits.maximumTotalBytes >= 0, limits.minimumFreeBytes >= 0 else { throw Failure.capacity }
                guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
                let check = try prepare("select 1 from stage_records where attachment is not null limit 1")
                let status = sqlite3_step(check)
                sqlite3_finalize(check)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.storage }
                guard status == SQLITE_ROW else { return }
                guard let sourceDirectory else { throw Failure.attachmentUnavailable }
                let sourceRoot = sourceDirectory.standardizedFileURL.path
                let targetRoot = targetDirectory.standardizedFileURL.path
                let (sourceFD, sourceID, missingRoot) = try Self.openSourceRoot(sourceRoot)
                defer { close(sourceFD) }
                let targetFD = open(targetRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard targetFD >= 0 else { throw Failure.storage }
                defer { close(targetFD) }
                let stageFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard stageFD >= 0 else { throw Failure.storage }
                defer { close(stageFD) }
                var stageInfo = stat()
                var targetInfo = stat()
                guard fstat(stageFD, &stageInfo) == 0, fstat(targetFD, &targetInfo) == 0 else { throw Failure.storage }
                guard stageInfo.st_dev == targetInfo.st_dev else { throw Failure.differentVolumes }
                try recordRoots(sourceRoot: sourceRoot, targetRoot: targetRoot, sourceID: sourceID, targetID: Self.directoryIdentity(targetFD))
                try prepareMappings(isAllowed: isAllowed)
                try preflightAttachments(sourceFD: sourceFD, sourceRoot: sourceRoot, missingRoot: missingRoot, stageFD: stageFD, limits: limits, isAllowed: isAllowed)
            }
        }
    }

    public func missingAttachmentCount() throws -> Int {
        try queue.sync {
            try withStageLock {
                let query = try prepare("select count(*) from stage_attachments where missing = 1")
                defer { sqlite3_finalize(query) }
                guard sqlite3_step(query) == SQLITE_ROW else { throw Failure.storage }
                return Int(sqlite3_column_int64(query, 0))
            }
        }
    }

    public func prepareAttachments(from sourceDirectory: URL?, to targetDirectory: URL, limits: AttachmentLimits = .init(), isAllowed: () -> Bool) throws -> Int {
        try queue.sync {
          try withStageLock {
            try reloadState()
            guard complete else { throw Failure.incomplete }
            let mode = try prepare("select records_only from stage_state")
            guard sqlite3_step(mode) == SQLITE_ROW, sqlite3_column_int(mode, 0) == 0 else { sqlite3_finalize(mode); throw Failure.storage }
            sqlite3_finalize(mode)
            try execute("update stage_state set attachments_ready = 0")
            guard isAllowed() else { throw Failure.accessChanged }
            guard limits.maximumFileBytes >= 0, limits.maximumTotalBytes >= 0, limits.minimumFreeBytes >= 0 else { throw Failure.capacity }
            guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
            let check = try prepare("select 1 from stage_records where attachment is not null limit 1")
            let checkStatus = sqlite3_step(check)
            sqlite3_finalize(check)
            guard checkStatus == SQLITE_ROW || checkStatus == SQLITE_DONE else { throw Failure.storage }
            if checkStatus == SQLITE_DONE {
                try execute("update stage_state set attachments_ready = 1")
                return 0
            }
            guard let sourceDirectory else { throw Failure.attachmentUnavailable }
            let sourceRoot = sourceDirectory.standardizedFileURL.path
            let targetRoot = targetDirectory.standardizedFileURL.path
            let (sourceFD, sourceID, missingRoot) = try Self.openSourceRoot(sourceRoot)
            defer { close(sourceFD) }
            let targetFD = open(targetRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard targetFD >= 0 else { throw Failure.storage }
            defer { close(targetFD) }
            let stageFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard stageFD >= 0 else { throw Failure.storage }
            defer { close(stageFD) }
            var stageInfo = stat()
            var targetInfo = stat()
            guard fstat(stageFD, &stageInfo) == 0, fstat(targetFD, &targetInfo) == 0 else { throw Failure.storage }
            guard stageInfo.st_dev == targetInfo.st_dev else { throw Failure.differentVolumes }
            let targetID = try Self.directoryIdentity(targetFD)
            try recordRoots(sourceRoot: sourceRoot, targetRoot: targetRoot, sourceID: sourceID, targetID: targetID)
            try prepareMappings(isAllowed: isAllowed)
            try preflightAttachments(sourceFD: sourceFD, sourceRoot: sourceRoot, missingRoot: missingRoot, stageFD: stageFD, limits: limits, isAllowed: isAllowed)
            var cursor = ""
            var count = 0
            var totalBytes: Int64 = 0
            while true {
                guard isAllowed() else { throw Failure.accessChanged }
                let rows = try attachmentRows(after: cursor)
                if rows.isEmpty { break }
                for row in rows {
                    guard isAllowed() else { throw Failure.accessChanged }
                    if row.missing == 1 {
                        if missingRoot { try Self.verifyMissingRoot(sourceFD, path: sourceRoot) }
                        else {
                            var info = stat()
                            guard fstatat(sourceFD, row.sourceName, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw Failure.sourceChanged }
                        }
                        cursor = row.sourceName
                        continue
                    }
                    guard row.missing == 0 else { throw Failure.storage }
                    let input = openat(sourceFD, row.sourceName, O_RDONLY | O_NOFOLLOW)
                    guard input >= 0 else { throw Failure.attachmentUnavailable }
                    defer { close(input) }
                    let info = try Self.fileInfo(input)
                    guard info.st_size >= 0, info.st_size <= limits.maximumFileBytes else { throw Failure.capacity }
                    let (nextTotal, overflow) = totalBytes.addingReportingOverflow(info.st_size)
                    guard !overflow, nextTotal <= limits.maximumTotalBytes else { throw Failure.capacity }
                    totalBytes = nextTotal
                    let sourceStamp = Self.fileStamp(info)
                    if row.copied {
                        guard row.sourceStamp == sourceStamp else { throw Failure.sourceChanged }
                        let existing = openat(targetFD, row.targetName, O_RDONLY | O_NOFOLLOW)
                        guard existing >= 0 else { throw Failure.attachmentUnavailable }
                        let targetStamp: String
                        let targetIdentity: String
                        do { targetStamp = try Self.fileStamp(existing); targetIdentity = try Self.fileIdentity(existing) } catch { close(existing); throw error }
                        close(existing)
                        guard row.targetStamp == targetStamp, row.tempIdentity == targetIdentity else { throw Failure.sourceChanged }
                    } else {
                        try resetPartial(row, stageFD: stageFD, targetFD: targetFD)
                        let output = openat(stageFD, row.tempName, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
                        guard output >= 0 else { throw Failure.storage }
                        defer { close(output) }
                        try Self.copy(from: input, to: output, maximumBytes: limits.maximumFileBytes, isAllowed: isAllowed)
                        guard try Self.fileStamp(input) == sourceStamp else { throw Failure.sourceChanged }
                        guard fcntl(output, F_FULLFSYNC) == 0, fcntl(stageFD, F_FULLFSYNC) == 0 else { throw Failure.storage }
                        let tempIdentity = try Self.fileIdentity(output)
                        let tempContentStamp = try Self.contentStamp(output)
                        let staged = try prepare("update stage_attachments set staged = 1, source_stamp = ?, temp_identity = ?, temp_content_stamp = ? where source_name = ? and copied = 0")
                        defer { sqlite3_finalize(staged) }
                        guard sqlite3_bind_text(staged, 1, sourceStamp, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(staged, 2, tempIdentity, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(staged, 3, tempContentStamp, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(staged, 4, row.sourceName, -1, transient) == SQLITE_OK,
                              sqlite3_step(staged) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.storage }
                        let targetName = try linkTarget(stageFD: stageFD, targetFD: targetFD, row: row, tempIdentity: tempIdentity)
                        guard fcntl(targetFD, F_FULLFSYNC) == 0 else { throw Failure.storage }
                        let target = openat(targetFD, targetName, O_RDONLY | O_NOFOLLOW)
                        guard target >= 0 else { throw Failure.storage }
                        let targetStamp: String
                        do {
                            guard try Self.fileIdentity(target) == tempIdentity else { throw Failure.storage }
                            targetStamp = try Self.fileStamp(target)
                        } catch { close(target); throw error }
                        close(target)
                        let update = try prepare("update stage_attachments set copied = 1, target_stamp = ? where source_name = ? and target_name = ? and temp_identity = ?")
                        defer { sqlite3_finalize(update) }
                        guard sqlite3_bind_text(update, 1, targetStamp, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(update, 2, row.sourceName, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(update, 3, targetName, -1, transient) == SQLITE_OK,
                              sqlite3_bind_text(update, 4, tempIdentity, -1, transient) == SQLITE_OK,
                              sqlite3_step(update) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.storage }
                    }
                    cursor = row.sourceName
                    count += 1
                }
            }
            guard isAllowed() else { throw Failure.accessChanged }
            guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
            try execute("update stage_state set attachments_ready = 1")
            return count
          }
        }
    }

    public func validatePrepared(isAllowed: () -> Bool) throws {
        try queue.sync { try withStageLock { try reloadState(); try validatePreparedLocked(isAllowed: isAllowed) } }
    }

    func withVerifiedStage<T>(isAllowed: @escaping () -> Bool, _ body: (URL, Int64, String, () throws -> Void) throws -> T) throws -> T {
        try queue.sync {
          try withStageLock {
            try reloadState()
            try validatePreparedLocked(isAllowed: isAllowed)
            let session = directory.lastPathComponent
            guard session.hasPrefix("message-restore-"), UUID(uuidString: String(session.dropFirst("message-restore-".count))) != nil else { throw Failure.storage }
            return try body(directory.appendingPathComponent("stage.sqlite3"), account, session, { try self.validatePreparedLocked(isAllowed: isAllowed) })
          }
        }
    }

    func withCompleteStage<T>(isAllowed: () -> Bool, _ body: (URL, Int64) throws -> T) throws -> T {
        try queue.sync {
            try withStageLock {
                try reloadState()
                guard complete else { throw Failure.incomplete }
                guard isAllowed() else { throw Failure.accessChanged }
                guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
                return try body(directory.appendingPathComponent("stage.sqlite3"), account)
            }
        }
    }

    private func validatePreparedLocked(isAllowed: () -> Bool) throws {
        guard complete else { throw Failure.incomplete }
        guard isAllowed() else { throw Failure.accessChanged }
        guard try Self.identity(source.fileDescriptor) == sourceIdentity else { throw Failure.sourceChanged }
        let state = try prepare("select attachments_ready, source_root, target_root, source_directory_id, target_directory_id, records_only from stage_state")
        guard sqlite3_step(state) == SQLITE_ROW, sqlite3_column_int(state, 0) == 1 else { sqlite3_finalize(state); throw Failure.incomplete }
        let values = (1...4).map { sqlite3_column_text(state, Int32($0)).map { String(cString: $0) } }
        let recordsOnly = sqlite3_column_int(state, 5)
        sqlite3_finalize(state)
        guard recordsOnly == 0 || recordsOnly == 1 else { throw Failure.storage }
        if recordsOnly == 1 {
            let mappings = try prepare("select 1 from stage_attachments limit 1")
            let status = sqlite3_step(mappings)
            sqlite3_finalize(mappings)
            guard status == SQLITE_DONE else { throw Failure.storage }
            return
        }
        let count = try prepare("select count(*) from stage_records where attachment is not null")
        guard sqlite3_step(count) == SQLITE_ROW else { sqlite3_finalize(count); throw Failure.storage }
        let hasAttachments = sqlite3_column_int64(count, 0) > 0
        sqlite3_finalize(count)
        guard hasAttachments else { return }
        guard let sourceRoot = values[0], let targetRoot = values[1], let sourceID = values[2], let targetID = values[3] else { throw Failure.storage }
        let (sourceFD, currentSourceID, missingRoot) = try Self.openSourceRoot(sourceRoot)
        defer { close(sourceFD) }
        let targetFD = open(targetRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard targetFD >= 0 else { throw Failure.attachmentUnavailable }
        defer { close(targetFD) }
        let stageFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard stageFD >= 0 else { throw Failure.storage }
        defer { close(stageFD) }
        guard currentSourceID == sourceID, try Self.directoryIdentity(targetFD) == targetID else { throw Failure.sourceChanged }
        let missing = try prepare("select 1 from stage_records r left join stage_attachments a on a.source_name = r.attachment where r.attachment is not null and (a.source_name is null or (a.missing = 0 and a.copied != 1) or (a.missing = 1 and (a.copied != 0 or a.staged != 0 or a.temp_identity is not null)) or a.missing not in (0, 1)) limit 1")
        let missingStatus = sqlite3_step(missing)
        sqlite3_finalize(missing)
        guard missingStatus == SQLITE_DONE else { throw Failure.incomplete }
        let absent = try prepare("select source_name from stage_attachments where missing = 1")
        defer { sqlite3_finalize(absent) }
        while true {
            guard isAllowed() else { throw Failure.accessChanged }
            let status = sqlite3_step(absent)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW, let name = sqlite3_column_text(absent, 0) else { throw Failure.storage }
            if missingRoot { try Self.verifyMissingRoot(sourceFD, path: sourceRoot) }
            else {
                var info = stat()
                guard fstatat(sourceFD, String(cString: name), &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw Failure.sourceChanged }
            }
        }
        let query = try prepare("select source_name, target_name, source_stamp, target_stamp, temp_name, temp_identity from stage_attachments where copied = 1")
        defer { sqlite3_finalize(query) }
        while true {
            guard isAllowed() else { throw Failure.accessChanged }
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { break }
            guard !missingRoot else { throw Failure.sourceChanged }
            guard status == SQLITE_ROW, let sourceName = sqlite3_column_text(query, 0), let targetName = sqlite3_column_text(query, 1), let sourceStamp = sqlite3_column_text(query, 2), let targetStamp = sqlite3_column_text(query, 3), let tempName = sqlite3_column_text(query, 4), let tempIdentity = sqlite3_column_text(query, 5) else { throw Failure.storage }
            let input = openat(sourceFD, String(cString: sourceName), O_RDONLY | O_NOFOLLOW)
            guard input >= 0 else { throw Failure.attachmentUnavailable }
            let output = openat(targetFD, String(cString: targetName), O_RDONLY | O_NOFOLLOW)
            if output < 0 { close(input); throw Failure.attachmentUnavailable }
            let temporary = openat(stageFD, String(cString: tempName), O_RDONLY | O_NOFOLLOW)
            if temporary < 0 { close(input); close(output); throw Failure.attachmentUnavailable }
            let currentSource: String
            let currentTarget: String
            do {
                currentSource = try Self.fileStamp(input)
                currentTarget = try Self.fileStamp(output)
                guard try Self.fileIdentity(temporary) == String(cString: tempIdentity), try Self.fileIdentity(output) == String(cString: tempIdentity) else { throw Failure.sourceChanged }
            } catch {
                close(input)
                close(output)
                close(temporary)
                throw error
            }
            close(input)
            close(output)
            close(temporary)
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
            let insert = try prepare("insert or ignore into stage_attachments(source_name, target_name, temp_name) values (?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            while true {
                guard isAllowed() else { throw Failure.accessChanged }
                let status = sqlite3_step(query)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let sourceName = sqlite3_column_text(query, 0) else { throw Failure.storage }
                let name = String(cString: sourceName)
                guard sqlite3_bind_text(insert, 1, name, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, Self.targetName(name), -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 3, "attachment-\(UUID().uuidString)", -1, transient) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE, sqlite3_reset(insert) == SQLITE_OK else { throw Failure.storage }
                sqlite3_clear_bindings(insert)
            }
            try execute("commit")
        } catch {
            try? execute("rollback")
            throw error
        }
    }

    private struct AttachmentRow {
        let sourceName: String
        let targetName: String
        let tempName: String
        let copied: Bool
        let sourceStamp: String?
        let tempIdentity: String?
        let tempContentStamp: String?
        let targetStamp: String?
        let missing: Int32
    }

    private func attachmentRows(after cursor: String) throws -> [AttachmentRow] {
        let query = try prepare("select source_name, target_name, temp_name, copied, source_stamp, temp_identity, temp_content_stamp, target_stamp, missing from stage_attachments where source_name > ? order by source_name limit 128")
        defer { sqlite3_finalize(query) }
        guard sqlite3_bind_text(query, 1, cursor, -1, transient) == SQLITE_OK else { throw Failure.storage }
        var rows: [AttachmentRow] = []
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW, let source = sqlite3_column_text(query, 0), let target = sqlite3_column_text(query, 1), let temporary = sqlite3_column_text(query, 2) else { throw Failure.storage }
            rows.append(.init(sourceName: String(cString: source), targetName: String(cString: target), tempName: String(cString: temporary), copied: sqlite3_column_int(query, 3) != 0, sourceStamp: sqlite3_column_text(query, 4).map { String(cString: $0) }, tempIdentity: sqlite3_column_text(query, 5).map { String(cString: $0) }, tempContentStamp: sqlite3_column_text(query, 6).map { String(cString: $0) }, targetStamp: sqlite3_column_text(query, 7).map { String(cString: $0) }, missing: sqlite3_column_int(query, 8)))
        }
    }

    private func preflightAttachments(sourceFD: Int32, sourceRoot: String, missingRoot: Bool, stageFD: Int32, limits: AttachmentLimits, isAllowed: () -> Bool) throws {
        var total: Int64 = 0
        var needed: Int64 = 0
        var cursor = ""
        while true {
            let rows = try attachmentRows(after: cursor)
            if rows.isEmpty { break }
            for row in rows {
                guard isAllowed() else { throw Failure.accessChanged }
                if missingRoot { try Self.verifyMissingRoot(sourceFD, path: sourceRoot) }
                let input = missingRoot ? -1 : openat(sourceFD, row.sourceName, O_RDONLY | O_NOFOLLOW)
                if input < 0 {
                    let failure = missingRoot ? ENOENT : errno
                    guard failure == ENOENT else { throw Failure.attachmentUnavailable }
                    if !missingRoot {
                        var info = stat()
                        guard fstatat(sourceFD, row.sourceName, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw Failure.sourceChanged }
                    }
                    guard !row.copied, row.missing != 0, row.sourceStamp == nil, row.tempIdentity == nil else { throw Failure.sourceChanged }
                    var partial = stat()
                    guard fstatat(stageFD, row.tempName, &partial, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw Failure.sourceChanged }
                    if row.missing == -1 { try classifyAttachment(row.sourceName, missing: true, stamp: nil) }
                    else if row.missing != 1 { throw Failure.storage }
                    cursor = row.sourceName
                    continue
                }
                var info = stat()
                let valid = fstat(input, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size >= 0
                close(input)
                guard valid else { throw Failure.attachmentUnavailable }
                guard row.missing != 1 else { throw Failure.sourceChanged }
                let stamp = Self.fileStamp(info)
                if let previous = row.sourceStamp, previous != stamp { throw Failure.sourceChanged }
                if row.missing == -1 { try classifyAttachment(row.sourceName, missing: false, stamp: stamp) }
                else if row.missing != 0 || row.sourceStamp != stamp { throw Failure.sourceChanged }
                guard info.st_size <= limits.maximumFileBytes else { throw Failure.capacity }
                let (newTotal, overflow) = total.addingReportingOverflow(info.st_size)
                guard !overflow, newTotal <= limits.maximumTotalBytes else { throw Failure.capacity }
                total = newTotal
                if !row.copied {
                    let (newNeeded, neededOverflow) = needed.addingReportingOverflow(info.st_size)
                    guard !neededOverflow else { throw Failure.capacity }
                    needed = newNeeded
                }
                cursor = row.sourceName
            }
        }
        var filesystem = statfs()
        guard fstatfs(stageFD, &filesystem) == 0 else { throw Failure.storage }
        let (available, overflow) = UInt64(filesystem.f_bavail).multipliedReportingOverflow(by: UInt64(filesystem.f_bsize))
        guard !overflow, available >= UInt64(limits.minimumFreeBytes), UInt64(needed) <= available - UInt64(limits.minimumFreeBytes) else { throw Failure.capacity }
    }

    private func classifyAttachment(_ name: String, missing: Bool, stamp: String?) throws {
        let query = try prepare("update stage_attachments set missing = ?, source_stamp = ? where source_name = ? and missing = -1")
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int(query, 1, missing ? 1 : 0)
        if let stamp { guard sqlite3_bind_text(query, 2, stamp, -1, transient) == SQLITE_OK else { throw Failure.storage } }
        else { sqlite3_bind_null(query, 2) }
        guard sqlite3_bind_text(query, 3, name, -1, transient) == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure.storage }
    }

    private func resetPartial(_ row: AttachmentRow, stageFD: Int32, targetFD: Int32) throws {
        let temporary = openat(stageFD, row.tempName, O_RDONLY | O_NOFOLLOW)
        if temporary >= 0 {
            let identity: String
            let content: String
            do { identity = try Self.fileIdentity(temporary); content = try Self.contentStamp(temporary) } catch { close(temporary); throw error }
            close(temporary)
            if let expected = row.tempIdentity {
                guard expected == identity, row.tempContentStamp == content else { throw Failure.sourceChanged }
                guard try Self.reconcileTarget(stageFD: stageFD, targetFD: targetFD, targetName: row.targetName, expected: identity, content: content) else { throw Failure.sourceChanged }
            }
            guard unlinkat(stageFD, row.tempName, 0) == 0 else { throw Failure.storage }
        } else if errno != ENOENT {
            throw Failure.storage
        }
        let reset = try prepare("update stage_attachments set staged = 0, copied = 0, temp_identity = null, temp_content_stamp = null, target_stamp = null where source_name = ?")
        defer { sqlite3_finalize(reset) }
        guard sqlite3_bind_text(reset, 1, row.sourceName, -1, transient) == SQLITE_OK, sqlite3_step(reset) == SQLITE_DONE else { throw Failure.storage }
    }

    private func linkTarget(stageFD: Int32, targetFD: Int32, row: AttachmentRow, tempIdentity: String) throws -> String {
        var candidate = row.targetName
        for _ in 0..<4 {
            if linkat(stageFD, row.tempName, targetFD, candidate, 0) == 0 { return candidate }
            guard errno == EEXIST else { throw Failure.storage }
            let existing = openat(targetFD, candidate, O_RDONLY | O_NOFOLLOW)
            if existing >= 0 {
                let identity: String
                do { identity = try Self.fileIdentity(existing) } catch { close(existing); throw error }
                close(existing)
                if identity == tempIdentity { return candidate }
            }
            let replacement = Self.targetName(row.sourceName)
            try execute("begin immediate")
            do {
                let abandon = try prepare("insert or ignore into stage_abandoned(target_name) values (?)")
                defer { sqlite3_finalize(abandon) }
                guard sqlite3_bind_text(abandon, 1, candidate, -1, transient) == SQLITE_OK, sqlite3_step(abandon) == SQLITE_DONE else { throw Failure.storage }
                let update = try prepare("update stage_attachments set target_name = ? where source_name = ? and target_name = ? and copied = 0")
                defer { sqlite3_finalize(update) }
                guard sqlite3_bind_text(update, 1, replacement, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(update, 2, row.sourceName, -1, transient) == SQLITE_OK,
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

    private static func openSourceRoot(_ path: String) throws -> (Int32, String, Bool) {
        let source = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if source >= 0 {
            do { return (source, try directoryIdentity(source), false) }
            catch { close(source); throw error }
        }
        guard errno == ENOENT else { throw Failure.attachmentUnavailable }
        let parent = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
        let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Failure.attachmentUnavailable }
        do {
            try verifyMissingRoot(descriptor, path: path)
            return (descriptor, "missing:" + (try directoryIdentity(descriptor)), true)
        } catch { close(descriptor); throw error }
    }

    private static func verifyMissingRoot(_ parent: Int32, path: String) throws {
        let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw Failure.storage }
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { throw Failure.sourceChanged }
        guard errno == ENOENT else { throw Failure.attachmentUnavailable }
    }

    private static func directoryIdentity(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { throw Failure.storage }
        return "\(info.st_dev):\(info.st_ino)"
    }

    private static func fileStamp(_ fd: Int32) throws -> String {
        fileStamp(try fileInfo(fd))
    }

    private static func fileInfo(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.attachmentUnavailable }
        return info
    }

    private static func fileStamp(_ info: stat) -> String {
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    #if DEBUG
    static var quarantineBeforeRename: (() -> Void)?
    #endif

    static func reconcileTarget(stageFD: Int32, targetFD: Int32, targetName: String, expected: String, content: String) throws -> Bool {
        guard validTargetForRecovery(targetName) else { throw Failure.storage }
        let quarantine = "quarantine-" + targetName
        var info = stat()
        if fstatat(stageFD, quarantine, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Failure.storage }
            #if DEBUG
            quarantineBeforeRename?()
            #endif
            if renameatx_np(targetFD, targetName, stageFD, quarantine, UInt32(RENAME_EXCL)) != 0 {
                if errno == ENOENT { return true }
                throw Failure.storage
            }
            guard fcntl(stageFD, F_FULLFSYNC) == 0, fcntl(targetFD, F_FULLFSYNC) == 0 else { throw Failure.storage }
        }
        let isolated = openat(stageFD, quarantine, O_RDONLY | O_NOFOLLOW)
        let isOwned: Bool
        if isolated >= 0 {
            isOwned = (try? fileIdentity(isolated)) == expected && (try? contentStamp(isolated)) == content
            close(isolated)
        } else {
            isOwned = false
        }
        if isOwned {
            guard unlinkat(stageFD, quarantine, 0) == 0, fcntl(stageFD, F_FULLFSYNC) == 0 else { throw Failure.storage }
            return true
        }
        if renameatx_np(stageFD, quarantine, targetFD, targetName, UInt32(RENAME_EXCL)) == 0 {
            guard fcntl(targetFD, F_FULLFSYNC) == 0, fcntl(stageFD, F_FULLFSYNC) == 0 else { throw Failure.storage }
        }
        return false
    }

    private static func validTargetForRecovery(_ name: String) -> Bool {
        let pieces = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = pieces.first, first.hasPrefix("restore-"), UUID(uuidString: String(first.dropFirst("restore-".count))) != nil else { return false }
        if pieces.count == 1 { return true }
        return !pieces[1].isEmpty && pieces[1].utf8.count <= 16 && pieces[1].utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    private static func fileIdentity(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.attachmentUnavailable }
        return "\(info.st_dev):\(info.st_ino)"
    }

    private static func contentStamp(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.attachmentUnavailable }
        return "\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    private static func copy(from source: Int32, to target: Int32, maximumBytes: Int64, isAllowed: () -> Bool) throws {
        var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            guard isAllowed() else { throw Failure.accessChanged }
            let count = read(source, &buffer, buffer.count)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.storage
            }
            let (newTotal, overflow) = total.addingReportingOverflow(Int64(count))
            guard !overflow, newTotal <= maximumBytes else { throw Failure.capacity }
            total = newTotal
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

    private func withStageLock<T>(_ body: () throws -> T) throws -> T {
        guard lifecycleLock >= 0, db != nil else { throw Failure.storage }
        return try body()
    }

    private static func acquireLock(in directory: URL) throws -> Int32 {
        let lock = open(directory.appendingPathComponent("stage.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { throw Failure.storage }
        var info = stat()
        guard fstat(lock, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { close(lock); throw Failure.storage }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { close(lock); throw Failure.busy }
        return lock
    }

    private static func writeMarker(_ name: String, in directory: URL) throws {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw Failure.storage }
        defer { close(parent) }
        let pending = name + ".pending"
        let marker = openat(parent, pending, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard marker >= 0 else { throw Failure.storage }
        defer { close(marker) }
        let bytes = Array(directory.lastPathComponent.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { write(marker, $0.baseAddress!.advanced(by: offset), bytes.count - offset) }
            if written < 0 {
                if errno == EINTR { continue }
                throw Failure.storage
            }
            guard written > 0 else { throw Failure.storage }
            offset += written
        }
        guard fcntl(marker, F_FULLFSYNC) == 0, renameatx_np(parent, pending, parent, name, UInt32(RENAME_EXCL)) == 0,
              fcntl(parent, F_FULLFSYNC) == 0 else { throw Failure.storage }
    }

    static func markerValid(_ name: String, in directory: URL) throws -> Bool {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw Failure.storage }
        defer { close(parent) }
        let marker = openat(parent, name, O_RDONLY | O_NOFOLLOW)
        guard marker >= 0 else { return false }
        defer { close(marker) }
        var info = stat()
        let expected = Array(directory.lastPathComponent.utf8)
        guard fstat(marker, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size == expected.count else { return false }
        var bytes = [UInt8](repeating: 0, count: expected.count)
        var offset = 0
        while offset < bytes.count {
            let remaining = bytes.count - offset
            let count = bytes.withUnsafeMutableBytes { read(marker, $0.baseAddress!.advanced(by: offset), remaining) }
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.storage
            }
            guard count > 0 else { return false }
            offset += count
        }
        return bytes == expected
    }

    private func reloadState() throws {
        let query = try prepare("select account, identity, next_offset, cursor_state, complete, selected, other_accounts, cancelled from stage_state")
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW, sqlite3_column_int64(query, 0) == account,
              let blob = sqlite3_column_blob(query, 1) else { throw Failure.storage }
        let blobCount = Int(sqlite3_column_bytes(query, 1))
        guard blobCount > 0, blobCount <= 4096,
              let savedIdentity = try? JSONDecoder().decode(SourceIdentity.self, from: Data(bytes: blob, count: blobCount)),
              savedIdentity == sourceIdentity, let state = CursorState(rawValue: sqlite3_column_int(query, 3)) else { throw Failure.storage }
        let offset = sqlite3_column_int64(query, 2)
        let completeValue = sqlite3_column_int(query, 4)
        let selected = sqlite3_column_int64(query, 5)
        let other = sqlite3_column_int64(query, 6)
        guard sqlite3_column_int(query, 7) == 0 else { throw Failure.cancelled }
        guard (completeValue == 0 || completeValue == 1), offset >= 0, offset <= sourceIdentity.size,
              (completeValue == 1) == (offset == sourceIdentity.size), completeValue == 0 || state == .trailing,
              selected >= 0, other >= 0 else { throw Failure.storage }
        nextOffset = offset
        cursorState = state
        complete = completeValue == 1
        self.selected = selected
        otherAccounts = other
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
