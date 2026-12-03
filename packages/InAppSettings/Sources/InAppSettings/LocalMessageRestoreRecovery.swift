import Darwin
import Foundation
import SQLite3

public extension LocalMessageRestoreStage {
    func discard(targetDirectory: URL, deleted: LocalDeletedMessagesJournal) throws -> LocalMessageRestoreRecovery.Outcome {
        try releaseForRecovery()
        return try LocalMessageRestoreRecovery.recover(stageDirectory: directory, stagingRoot: directory.deletingLastPathComponent(), targetDirectory: targetDirectory, deleted: deleted)
    }
}

public enum LocalMessageRestoreRecovery {
    public static func stagingRoot(in container: URL) -> URL {
        container.appendingPathComponent("local-message-restore", isDirectory: true)
    }

    public enum Outcome { case discarded, committed, conflict }
    public struct ScanResult {
        public var discarded = 0
        public var committed = 0
        public var conflicts = 0
        public var busy = 0
        public var failed = 0
    }

    public static func recoverAll(stagingRoot: URL, targetDirectory: URL, deleted: LocalDeletedMessagesJournal) -> ScanResult {
        var result = ScanResult()
        guard let directories = try? FileManager.default.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil) else {
            result.failed += 1
            return result
        }
        for directory in directories {
            let name = directory.lastPathComponent
            guard name.hasPrefix("message-restore-"), UUID(uuidString: String(name.dropFirst("message-restore-".count))) != nil else { continue }
            do {
                switch try recover(stageDirectory: directory, stagingRoot: stagingRoot, targetDirectory: targetDirectory, deleted: deleted) {
                case .discarded: result.discarded += 1
                case .committed: result.committed += 1
                case .conflict: result.conflicts += 1
                }
            } catch LocalMessageRestoreStage.Failure.busy {
                result.busy += 1
            } catch {
                result.failed += 1
            }
        }
        return result
    }

    public static func recover(stageDirectory: URL, stagingRoot: URL, targetDirectory: URL, deleted: LocalDeletedMessagesJournal) throws -> Outcome {
        let stage = stageDirectory.standardizedFileURL
        let root = stagingRoot.standardizedFileURL
        let name = stage.lastPathComponent
        guard stage.deletingLastPathComponent() == root, name.hasPrefix("message-restore-"), UUID(uuidString: String(name.dropFirst("message-restore-".count))) != nil else { throw LocalMessageRestoreStage.Failure.storage }
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw LocalMessageRestoreStage.Failure.storage }
        defer { close(rootFD) }
        guard flock(rootFD, LOCK_EX) == 0 else { throw LocalMessageRestoreStage.Failure.storage }
        defer { flock(rootFD, LOCK_UN) }
        let stageFD = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard stageFD >= 0 else { throw LocalMessageRestoreStage.Failure.storage }
        defer { close(stageFD) }
        let lock = openat(stageFD, "stage.lock", O_RDWR | O_CREAT | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { throw LocalMessageRestoreStage.Failure.storage }
        defer { close(lock) }
        var lockInfo = stat()
        guard fstat(lock, &lockInfo) == 0, (lockInfo.st_mode & S_IFMT) == S_IFREG else { throw LocalMessageRestoreStage.Failure.storage }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw LocalMessageRestoreStage.Failure.busy }
        defer { flock(lock, LOCK_UN) }
        guard flock(rootFD, LOCK_UN) == 0 else { throw LocalMessageRestoreStage.Failure.storage }
        let ready = try LocalMessageRestoreStage.markerValid("stage.ready", in: stage)
        let owner = try LocalMessageRestoreStage.markerValid("stage.owner", in: stage)
        if !ready {
            let entries = try FileManager.default.contentsOfDirectory(atPath: stage.path)
            let allowed = Set(["stage.lock", "stage.owner", "stage.owner.pending", "stage.ready.pending", "stage.sqlite3", "stage.sqlite3-journal"])
            guard entries.allSatisfy({ allowed.contains($0) }) else { return .conflict }
            if !owner && entries.contains(where: { $0 != "stage.lock" && $0 != "stage.owner.pending" }) { return .conflict }
            for entry in ["stage.sqlite3-journal", "stage.sqlite3", "stage.ready.pending", "stage.owner.pending", "stage.owner", "stage.lock"] where entries.contains(entry) {
                var info = stat()
                guard fstatat(stageFD, entry, &info, AT_SYMLINK_NOFOLLOW) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                      unlinkat(stageFD, entry, 0) == 0 else { return .conflict }
            }
            guard fcntl(stageFD, F_FULLFSYNC) == 0, unlinkat(rootFD, name, AT_REMOVEDIR) == 0,
                  fcntl(rootFD, F_FULLFSYNC) == 0 else { throw LocalMessageRestoreStage.Failure.storage }
            return .discarded
        }
        guard owner else { return .conflict }
        var before = stat()
        if fstatat(stageFD, "stage.sqlite3", &before, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT, try FileManager.default.contentsOfDirectory(atPath: stage.path).allSatisfy({ $0 == "stage.lock" }) else { throw LocalMessageRestoreStage.Failure.storage }
            guard unlinkat(stageFD, "stage.lock", 0) == 0, unlinkat(rootFD, name, AT_REMOVEDIR) == 0 else { throw LocalMessageRestoreStage.Failure.storage }
            return .discarded
        }
        guard (before.st_mode & S_IFMT) == S_IFREG else { throw LocalMessageRestoreStage.Failure.storage }
        var database: OpaquePointer?
        let path = stage.appendingPathComponent("stage.sqlite3").path
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let database else {
            if let database { sqlite3_close_v2(database) }
            throw LocalMessageRestoreStage.Failure.storage
        }
        var closed = false
        defer { if !closed { sqlite3_close_v2(database) } }
        var after = stat()
        guard fstatat(stageFD, "stage.sqlite3", &after, AT_SYMLINK_NOFOLLOW) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino else { throw LocalMessageRestoreStage.Failure.storage }
        var state: OpaquePointer?
        guard sqlite3_prepare_v2(database, "select account, target_root, target_directory_id from stage_state", -1, &state, nil) == SQLITE_OK, let state else { throw LocalMessageRestoreStage.Failure.storage }
        guard sqlite3_step(state) == SQLITE_ROW else { sqlite3_finalize(state); throw LocalMessageRestoreStage.Failure.storage }
        let account = sqlite3_column_int64(state, 0)
        let storedRoot = sqlite3_column_text(state, 1).map { String(cString: $0) }
        let storedID = sqlite3_column_text(state, 2).map { String(cString: $0) }
        guard sqlite3_step(state) == SQLITE_DONE else { sqlite3_finalize(state); throw LocalMessageRestoreStage.Failure.storage }
        sqlite3_finalize(state)
        let targetRoot = targetDirectory.standardizedFileURL.path
        var targetFD: Int32 = -1
        defer { if targetFD >= 0 { close(targetFD) } }
        if let storedRoot {
            guard storedRoot == targetRoot, let storedID else { throw LocalMessageRestoreStage.Failure.storage }
            targetFD = open(targetRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard targetFD >= 0, try directoryIdentity(targetFD) == storedID else { throw LocalMessageRestoreStage.Failure.storage }
        } else if storedID != nil {
            throw LocalMessageRestoreStage.Failure.storage
        }
        if storedRoot == nil {
            var mappings: OpaquePointer?
            guard sqlite3_prepare_v2(database, "select 1 from stage_attachments limit 1", -1, &mappings, nil) == SQLITE_OK, let mappings else { throw LocalMessageRestoreStage.Failure.storage }
            let mappingStatus = sqlite3_step(mappings)
            sqlite3_finalize(mappings)
            guard mappingStatus == SQLITE_DONE else { throw LocalMessageRestoreStage.Failure.storage }
        }
        let applied = try deleted.restoreRecoveryStatus(session: name, account: account)
        return try { () throws -> Outcome in
            guard sqlite3_exec(database, "begin immediate", nil, nil, nil) == SQLITE_OK else { throw LocalMessageRestoreStage.Failure.busy }
            guard sqlite3_exec(database, "update stage_state set cancelled = 1, attachments_ready = 0", nil, nil, nil) == SQLITE_OK,
                  sqlite3_exec(database, "commit", nil, nil, nil) == SQLITE_OK else {
                _ = sqlite3_exec(database, "rollback", nil, nil, nil)
                throw LocalMessageRestoreStage.Failure.storage
            }
            var rows: OpaquePointer?
            guard sqlite3_prepare_v2(database, "select target_name, temp_name, temp_identity, temp_content_stamp, copied, target_stamp from stage_attachments", -1, &rows, nil) == SQLITE_OK, let rows else { throw LocalMessageRestoreStage.Failure.storage }
            var conflict = false
            var temporaryNames = Set<String>()
            while true {
                let status = sqlite3_step(rows)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let targetValue = sqlite3_column_text(rows, 0), let tempValue = sqlite3_column_text(rows, 1) else { sqlite3_finalize(rows); throw LocalMessageRestoreStage.Failure.storage }
                let targetName = String(cString: targetValue)
                let tempName = String(cString: tempValue)
                let expected = sqlite3_column_text(rows, 2).map { String(cString: $0) }
                let expectedContent = sqlite3_column_text(rows, 3).map { String(cString: $0) }
                let copied = sqlite3_column_int(rows, 4) != 0
                let expectedStamp = sqlite3_column_text(rows, 5).map { String(cString: $0) }
                guard validTarget(targetName), validTemporary(tempName), temporaryNames.insert(tempName).inserted else { sqlite3_finalize(rows); throw LocalMessageRestoreStage.Failure.storage }
                guard (!copied || (expected != nil && expectedStamp != nil)), (expected == nil || expectedContent != nil) else { sqlite3_finalize(rows); throw LocalMessageRestoreStage.Failure.storage }
                var preserveTemporary = false
                if applied, targetFD >= 0, let expected {
                    let target = openat(targetFD, targetName, O_RDONLY | O_NOFOLLOW)
                    if target >= 0 {
                        let actual = try? fileIdentity(target)
                        close(target)
                        if actual != expected { conflict = true; preserveTemporary = true }
                    } else {
                        conflict = true
                        preserveTemporary = true
                    }
                }
                if !applied, targetFD >= 0, let expected, let expectedContent {
                    if try !LocalMessageRestoreStage.reconcileTarget(stageFD: stageFD, targetFD: targetFD, targetName: targetName, expected: expected, content: expectedContent) {
                        conflict = true
                        preserveTemporary = true
                    }
                }
                let temporary = openat(stageFD, tempName, O_RDONLY | O_NOFOLLOW)
                if temporary >= 0 {
                    let actual = try? fileIdentity(temporary)
                    close(temporary)
                    if !preserveTemporary && actual != nil && (expected == nil || actual == expected) {
                        if unlinkat(stageFD, tempName, 0) != 0 && errno != ENOENT { conflict = true }
                    } else {
                        conflict = true
                    }
                } else if errno != ENOENT {
                    conflict = true
                }
            }
            sqlite3_finalize(rows)
            let remaining = try FileManager.default.contentsOfDirectory(atPath: stage.path)
            if remaining.contains(where: { !["stage.sqlite3", "stage.lock", "stage.owner", "stage.ready"].contains($0) }) { conflict = true }
            if conflict { return .conflict }
            guard sqlite3_close(database) == SQLITE_OK else { throw LocalMessageRestoreStage.Failure.storage }
            closed = true
            var current = stat()
            guard fstatat(stageFD, "stage.sqlite3", &current, AT_SYMLINK_NOFOLLOW) == 0, current.st_dev == before.st_dev, current.st_ino == before.st_ino else { throw LocalMessageRestoreStage.Failure.storage }
            guard unlinkat(stageFD, "stage.ready", 0) == 0, fcntl(stageFD, F_FULLFSYNC) == 0,
                  unlinkat(stageFD, "stage.sqlite3", 0) == 0, unlinkat(stageFD, "stage.owner", 0) == 0, unlinkat(stageFD, "stage.lock", 0) == 0,
                  fcntl(stageFD, F_FULLFSYNC) == 0, unlinkat(rootFD, name, AT_REMOVEDIR) == 0, fcntl(rootFD, F_FULLFSYNC) == 0 else { throw LocalMessageRestoreStage.Failure.storage }
            return applied ? .committed : .discarded
        }()
    }

    private static func validTemporary(_ name: String) -> Bool {
        name.hasPrefix("attachment-") && UUID(uuidString: String(name.dropFirst("attachment-".count))) != nil
    }

    private static func validTarget(_ name: String) -> Bool {
        let pieces = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = pieces.first, first.hasPrefix("restore-"), UUID(uuidString: String(first.dropFirst("restore-".count))) != nil else { return false }
        if pieces.count == 1 { return true }
        return !pieces[1].isEmpty && pieces[1].utf8.count <= 16 && pieces[1].utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    private static func directoryIdentity(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { throw LocalMessageRestoreStage.Failure.storage }
        return "\(info.st_dev):\(info.st_ino)"
    }

    private static func fileIdentity(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw LocalMessageRestoreStage.Failure.storage }
        return "\(info.st_dev):\(info.st_ino)"
    }

    private static func contentStamp(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw LocalMessageRestoreStage.Failure.storage }
        return "\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    private static func fileStamp(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw LocalMessageRestoreStage.Failure.storage }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }
}
