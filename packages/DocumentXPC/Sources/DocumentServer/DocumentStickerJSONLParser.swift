import Darwin
import DocumentXPC
import Foundation

enum DocumentStickerJSONLError: Error {
    case invalid
    case changed
    case cancelled
    case io
}

enum DocumentStickerJSONLParser {
    private struct RawRecord: Decodable {
        let id: String
        let captionPrimary: String
        let captionEnglish: String
        let tags: [String]
        let hasText: Bool
    }

    static func parse(fd: Int32, offset: Int64, expected: DocumentStickerJSONLIdentity?, cancelled: () -> Bool) throws -> DocumentStickerJSONLBatch {
        if cancelled() { throw DocumentStickerJSONLError.cancelled }
        let identity = try fileIdentity(fd)
        guard expected == nil || expected == identity else { throw DocumentStickerJSONLError.changed }
        guard (0...identity.size).contains(offset) else { throw DocumentStickerJSONLError.invalid }
        let length = min(DocumentStickerJSONLLimits.maximumScanBytes, Int(identity.size - offset))
        var bytes = Data(count: length)
        var read = 0
        try bytes.withUnsafeMutableBytes { buffer in
            while read < length {
                if cancelled() { throw DocumentStickerJSONLError.cancelled }
                let amount = pread(fd, buffer.baseAddress!.advanced(by: read), length - read, off_t(offset) + off_t(read))
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw DocumentStickerJSONLError.io }
                read += amount
            }
        }
        var records: [DocumentStickerJSONLRecord] = []
        var rejected = 0
        var position = 0
        let decoder = JSONDecoder()
        while position < bytes.count && records.count < DocumentStickerJSONLLimits.maximumBatch {
            if cancelled() { throw DocumentStickerJSONLError.cancelled }
            let newline = bytes[position...].firstIndex(of: 10)
            if newline == nil && offset + Int64(bytes.count) < identity.size {
                if position == 0 { throw DocumentStickerJSONLError.invalid }
                break
            }
            let end = newline ?? bytes.count
            guard end - position <= DocumentStickerJSONLLimits.maximumLineBytes else { throw DocumentStickerJSONLError.invalid }
            let line = bytes.subdata(in: position..<end)
            position = newline == nil ? end : end + 1
            if line.isEmpty { continue }
            guard let raw = try? decoder.decode(RawRecord.self, from: line) else { rejected += 1; continue }
            let parts = raw.id.split(separator: "_", omittingEmptySubsequences: false)
            guard parts.count == 2, let namespace = Int32(parts[0]), let id = Int64(parts[1]) else { rejected += 1; continue }
            let value = DocumentStickerJSONLRecord(namespace: namespace, id: id, captionPrimary: raw.captionPrimary, captionEnglish: raw.captionEnglish, tags: raw.tags, hasText: raw.hasText)
            guard value.isValid else { rejected += 1; continue }
            records.append(value)
        }
        guard try fileIdentity(fd) == identity else { throw DocumentStickerJSONLError.changed }
        let next = offset + Int64(position)
        return DocumentStickerJSONLBatch(identity: identity, nextOffset: next, records: records, rejected: rejected, complete: next == identity.size)
    }

    private static func fileIdentity(_ fd: Int32) throws -> DocumentStickerJSONLIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw DocumentStickerJSONLError.io }
        guard (info.st_mode & S_IFMT) == S_IFREG, (0...off_t(DocumentStickerJSONLLimits.maximumFileBytes)).contains(info.st_size) else { throw DocumentStickerJSONLError.invalid }
        return DocumentStickerJSONLIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }
}
