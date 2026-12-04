import Darwin
import Foundation
import TelegramCore

public enum LocalMessageBackupExporter {
    private struct PayloadMetadata: Decodable { let isSyntheticText: Bool? }
    public enum ExportError: Error {
        case accessChanged
        case peerUnavailable
        case archiveChanged
        case attachmentUnavailable
        case io
    }

    public static func export(account: Int64, to destination: URL, attachmentsRoot: URL, deleted: LocalDeletedMessagesJournal, edits: LocalEditHistoryJournal, isPeerAllowed: (Int64) -> Bool, isAllowed: () -> Bool, validatePublication: () throws -> Void) throws -> Int {
        guard isAllowed() else { throw ExportError.accessChanged }
        guard case let .success(firstEditPage) = edits.backupPage(account: account) else { throw ExportError.io }
        let fileManager = FileManager.default
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".telegram-backup-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: stage) }
        let recordsPath = stage.appendingPathComponent("records.json").path
        let output = open(recordsPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard output >= 0 else { throw ExportError.io }
        defer { close(output) }
        let root = attachmentsRoot.standardizedFileURL
        var rootFD: Int32 = -1
        defer { if rootFD >= 0 { close(rootFD) } }
        var copied = Set<String>()
        var count = 0
        let encoder = JSONEncoder()
        func append(_ record: MessageSavingRecord) throws {
            guard isAllowed() else { throw ExportError.accessChanged }
            guard isPeerAllowed(record.peerId) else { throw ExportError.peerUnavailable }
            if let path = record.mediaPath {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                let name = url.lastPathComponent
                guard name != ".", name != "..", !name.isEmpty, url.deletingLastPathComponent() == root else { throw ExportError.attachmentUnavailable }
                if !copied.contains(name) {
                    if rootFD < 0 {
                        rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                        guard rootFD >= 0 else { throw ExportError.attachmentUnavailable }
                        try fileManager.createDirectory(at: stage.appendingPathComponent("Saved Attachments", isDirectory: true), withIntermediateDirectories: false)
                    }
                    let input = openat(rootFD, name, O_RDONLY | O_NOFOLLOW)
                    guard input >= 0 else { throw ExportError.attachmentUnavailable }
                    defer { close(input) }
                    var info = stat()
                    guard fstat(input, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw ExportError.attachmentUnavailable }
                    let attachment = stage.appendingPathComponent("Saved Attachments", isDirectory: true).appendingPathComponent(name).path
                    let target = open(attachment, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
                    guard target >= 0 else { throw ExportError.io }
                    defer { close(target) }
                    var buffer = [UInt8](repeating: 0, count: 65536)
                    while true {
                        guard isAllowed() else { throw ExportError.accessChanged }
                        let readCount = read(input, &buffer, buffer.count)
                        if readCount == 0 { break }
                        if readCount < 0 {
                            if errno == EINTR { continue }
                            throw ExportError.io
                        }
                        try writeAll(target, Data(buffer.prefix(readCount)))
                    }
                    var after = stat()
                    guard fstat(input, &after) == 0, info.st_dev == after.st_dev, info.st_ino == after.st_ino, info.st_size == after.st_size, info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw ExportError.archiveChanged }
                    guard fsync(target) == 0 else { throw ExportError.io }
                    copied.insert(name)
                }
            }
            if count != 0 { try writeAll(output, Data(",".utf8)) }
            var payload = try encoder.encode(record)
            switch deleted.isSyntheticText(record) {
            case .success(true):
                if try JSONDecoder().decode(PayloadMetadata.self, from: payload).isSyntheticText != true {
                    guard payload.last == 0x7d else { throw ExportError.io }
                    payload.removeLast()
                    payload.append(contentsOf: ",\"isSyntheticText\":true}".utf8)
                }
            case .success(false): break
            case .failure: throw ExportError.archiveChanged
            }
            if record.mediaPath == nil {
                switch deleted.missingAttachmentName(record) {
                case let .success(name?):
                    guard payload.last == 0x7d else { throw ExportError.io }
                    payload.removeLast()
                    payload.append(contentsOf: ",\"mediaPath\":".utf8)
                    payload.append(try encoder.encode(name))
                    payload.append(0x7d)
                case .success(nil): break
                case .failure: throw ExportError.archiveChanged
                }
            }
            try writeAll(output, payload)
            count += 1
        }
        try writeAll(output, Data("[".utf8))
        var cursor: Int64?
        var through: Int64?
        var revision: Int?
        var databaseId: String?
        repeat {
            guard isAllowed() else { throw ExportError.accessChanged }
            let page: LocalDeletedMessagesJournal.BackupPage
            switch deleted.backupPage(account: account, after: cursor, through: through, revision: revision) {
            case let .success(value): page = value
            case .failure(.changed): throw ExportError.archiveChanged
            case .failure: throw ExportError.io
            }
            if let databaseId, databaseId != page.databaseId { throw ExportError.archiveChanged }
            for record in page.records { try append(record) }
            cursor = page.nextCursor
            through = page.through
            revision = page.revision
            databaseId = page.databaseId
        } while cursor != nil
        for record in firstEditPage.records { try append(record) }
        var editCursor = firstEditPage.nextCursor
        while let cursor = editCursor {
            guard isAllowed() else { throw ExportError.accessChanged }
            let page: LocalEditHistoryJournal.BackupPage
            switch edits.backupPage(account: account, after: cursor, through: firstEditPage.through, revision: firstEditPage.revision) {
            case let .success(value): page = value
            case .failure(.changed): throw ExportError.archiveChanged
            case .failure: throw ExportError.io
            }
            guard page.databaseId == firstEditPage.databaseId else { throw ExportError.archiveChanged }
            for record in page.records { try append(record) }
            editCursor = page.nextCursor
        }
        try writeAll(output, Data("]".utf8))
        guard fsync(output) == 0 else { throw ExportError.io }
        guard isAllowed() else { throw ExportError.accessChanged }
        guard let revision, let databaseId, deleted.isBackupSnapshotCurrent(revision: revision, databaseId: databaseId), edits.isBackupSnapshotCurrent(firstEditPage.revision) else { throw ExportError.archiveChanged }
        if Thread.isMainThread {
            try validatePublication()
            try fileManager.moveItem(at: stage, to: destination)
        } else {
            try DispatchQueue.main.sync {
                try validatePublication()
                try fileManager.moveItem(at: stage, to: destination)
            }
        }
        return count
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let result = write(fd, base.advanced(by: offset), bytes.count - offset)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw ExportError.io
                }
                guard result > 0 else { throw ExportError.io }
                offset += result
            }
        }
    }
}
