import Darwin
import DocumentXPC
import Foundation

enum DocumentSavedMessagesFileError: Error {
    case invalid, changed, cancelled, io
}

enum DocumentSavedMessagesFileParser {
    static func parse(fd: Int32, offset: Int64, expected: DocumentStickerJSONLIdentity?, cancelled: () -> Bool) throws -> DocumentSavedMessagesFilePage {
        if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
        let identity = try fileIdentity(fd)
        guard (offset == 0 || expected != nil), expected == nil || expected == identity, offset >= 0, offset < identity.size else { throw DocumentSavedMessagesFileError.invalid }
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
        func skipWhitespace() {
            while position < bytes.count && (bytes[position] == 32 || bytes[position] == 10 || bytes[position] == 13 || bytes[position] == 9) { position += 1 }
        }
        func finish(_ records: [DocumentSavedMessageRecord], complete: Bool, next: Int) throws -> DocumentSavedMessagesFilePage {
            if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
            guard try fileIdentity(fd) == identity else { throw DocumentSavedMessagesFileError.changed }
            let page = DocumentSavedMessagesFilePage(identity: identity, nextOffset: complete ? identity.size : offset + Int64(next), records: records, complete: complete)
            guard page.isValid else { throw DocumentSavedMessagesFileError.invalid }
            return page
        }
        skipWhitespace()
        guard position < bytes.count, bytes[position] == (offset == 0 ? 91 : 44) else { throw DocumentSavedMessagesFileError.invalid }
        position += 1
        skipWhitespace()
        if offset == 0 && position < bytes.count && bytes[position] == 93 {
            position += 1
            skipWhitespace()
            guard position == bytes.count, offset + Int64(position) == identity.size else { throw DocumentSavedMessagesFileError.invalid }
            return try finish([], complete: true, next: position)
        }
        var records: [DocumentSavedMessageRecord] = []
        var previousSeparator: Int?
        while true {
            if cancelled() { throw DocumentSavedMessagesFileError.cancelled }
            guard position < bytes.count, bytes[position] == 123 else { throw DocumentSavedMessagesFileError.invalid }
            let start = position
            var stack: [UInt8] = []
            var inString = false
            var escaped = false
            var finished = false
            while position < bytes.count {
                if position - start > DocumentSavedMessagesFileLimits.maximumRecordBytes { throw DocumentSavedMessagesFileError.invalid }
                let byte = bytes[position]
                position += 1
                if inString {
                    if escaped { escaped = false }
                    else if byte == 92 { escaped = true }
                    else if byte == 34 { inString = false }
                } else if byte == 34 {
                    inString = true
                } else if byte == 123 || byte == 91 {
                    stack.append(byte)
                    guard stack.count <= 128 else { throw DocumentSavedMessagesFileError.invalid }
                } else if byte == 125 || byte == 93 {
                    guard let open = stack.popLast(), (open == 123 && byte == 125) || (open == 91 && byte == 93) else { throw DocumentSavedMessagesFileError.invalid }
                    if stack.isEmpty { finished = true; break }
                }
            }
            if !finished {
                if let previousSeparator, !records.isEmpty { return try finish(records, complete: false, next: previousSeparator) }
                throw DocumentSavedMessagesFileError.invalid
            }
            guard position - start <= DocumentSavedMessagesFileLimits.maximumRecordBytes,
                  let source = try? JSONDecoder().decode(DocumentSavedMessagesBackupParser.SourceRecord.self, from: data.subdata(in: start..<position)),
                  let record = source.validated() else { throw DocumentSavedMessagesFileError.invalid }
            records.append(record)
            skipWhitespace()
            if position == bytes.count {
                if let previousSeparator, records.count > 1 {
                    records.removeLast()
                    return try finish(records, complete: false, next: previousSeparator)
                }
                throw DocumentSavedMessagesFileError.invalid
            }
            if bytes[position] == 93 {
                position += 1
                skipWhitespace()
                guard position == bytes.count, offset + Int64(position) == identity.size else { throw DocumentSavedMessagesFileError.invalid }
                return try finish(records, complete: true, next: position)
            }
            guard bytes[position] == 44 else { throw DocumentSavedMessagesFileError.invalid }
            let separator = position
            if records.count >= DocumentSavedMessagesFileLimits.maximumBatch { return try finish(records, complete: false, next: separator) }
            previousSeparator = separator
            position += 1
            skipWhitespace()
            if position == bytes.count { return try finish(records, complete: false, next: separator) }
        }
    }

    private static func fileIdentity(_ fd: Int32) throws -> DocumentStickerJSONLIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw DocumentSavedMessagesFileError.io }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0, info.st_size <= DocumentSavedMessagesFileLimits.maximumFileBytes else { throw DocumentSavedMessagesFileError.invalid }
        return DocumentStickerJSONLIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }
}
