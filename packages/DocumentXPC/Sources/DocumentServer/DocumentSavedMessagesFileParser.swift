import Darwin
import DocumentXPC
import Foundation

enum DocumentSavedMessagesFileError: Error {
    case invalid, changed, cancelled, io
}

enum DocumentSavedMessagesFileParser {
    static func parse(fd: Int32, offset: Int64, expected: DocumentStickerJSONLIdentity?, continuation: DocumentSavedMessagesCursorState = .start, legacy: Bool = false, cancelled: () -> Bool) throws -> DocumentSavedMessagesFilePage {
        if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
        let identity = try fileIdentity(fd)
        guard (offset == 0 ? expected == nil && continuation == .start : expected != nil), expected == nil || expected == identity, offset >= 0, offset < identity.size else { throw DocumentSavedMessagesFileError.invalid }
        let length = min(DocumentSavedMessagesFileLimits.maximumScanBytes, Int(identity.size - offset))
        var data = Data(count: length)
        var read = 0
        try data.withUnsafeMutableBytes { buffer in
            while read < length {
                if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
                let count = pread(fd, buffer.baseAddress!.advanced(by: read), length - read, off_t(offset) + off_t(read))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw DocumentSavedMessagesFileError.io }
                read += count
            }
        }
        let bytes = [UInt8](data)
        var position = 0
        var state = continuation
        var records: [DocumentSavedMessageRecord] = []
        func finish() throws -> DocumentSavedMessagesFilePage {
            if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
            guard try fileIdentity(fd) == identity else { throw DocumentSavedMessagesFileError.changed }
            let next = offset + Int64(position)
            let complete = next == identity.size
            guard position > 0, !complete || state == .trailing else { throw DocumentSavedMessagesFileError.invalid }
            let page = DocumentSavedMessagesFilePage(identity: identity, nextOffset: next, records: records, complete: complete, continuation: state)
            guard page.isValid(legacy: legacy) else { throw DocumentSavedMessagesFileError.invalid }
            return page
        }
        while position < bytes.count {
            if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
            let byte = bytes[position]
            if byte == 32 || byte == 10 || byte == 13 || byte == 9 {
                position += 1
                continue
            }
            switch state {
            case .start:
                guard byte == 91 else { throw DocumentSavedMessagesFileError.invalid }
                position += 1
                state = .firstRecordOrEnd
            case .firstRecordOrEnd where byte == 93:
                position += 1
                state = .trailing
            case .firstRecordOrEnd, .record:
                guard byte == 123 else { throw DocumentSavedMessagesFileError.invalid }
                let start = position
                var stack: [UInt8] = []
                var inString = false
                var escaped = false
                var finished = false
                while position < bytes.count {
                    if position - start > DocumentSavedMessagesFileLimits.maximumRecordBytes { throw DocumentSavedMessagesFileError.invalid }
                    let value = bytes[position]
                    position += 1
                    if inString {
                        if escaped { escaped = false }
                        else if value == 92 { escaped = true }
                        else if value == 34 { inString = false }
                    } else if value == 34 {
                        inString = true
                    } else if value == 123 || value == 91 {
                        stack.append(value)
                        guard stack.count <= 128 else { throw DocumentSavedMessagesFileError.invalid }
                    } else if value == 125 || value == 93 {
                        guard let open = stack.popLast(), (open == 123 && value == 125) || (open == 91 && value == 93) else { throw DocumentSavedMessagesFileError.invalid }
                        if stack.isEmpty { finished = true; break }
                    }
                }
                if !finished {
                    guard start > 0, offset + Int64(bytes.count) < identity.size else { throw DocumentSavedMessagesFileError.invalid }
                    position = start
                    return try finish()
                }
                guard position - start <= DocumentSavedMessagesFileLimits.maximumRecordBytes,
                      let source = try? JSONDecoder().decode(DocumentSavedMessagesBackupParser.SourceRecord.self, from: data.subdata(in: start..<position)),
                      let record = source.validated(legacy: legacy) else { throw DocumentSavedMessagesFileError.invalid }
                records.append(record)
                state = .afterRecord
                if records.count >= DocumentSavedMessagesFileLimits.maximumBatch { return try finish() }
            case .afterRecord:
                if byte == 44 {
                    position += 1
                    state = .record
                } else if byte == 93 {
                    position += 1
                    state = .trailing
                } else {
                    throw DocumentSavedMessagesFileError.invalid
                }
            case .trailing:
                throw DocumentSavedMessagesFileError.invalid
            }
        }
        return try finish()
    }

    private static func fileIdentity(_ fd: Int32) throws -> DocumentStickerJSONLIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw DocumentSavedMessagesFileError.io }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0, info.st_size <= DocumentSavedMessagesFileLimits.maximumFileBytes else { throw DocumentSavedMessagesFileError.invalid }
        return DocumentStickerJSONLIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }
}
