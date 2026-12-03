import Darwin
import Foundation
import DocumentXPC

enum DocumentStickerImportStreamError: Error {
    case invalid
    case cancelled
    case io
}

enum DocumentStickerImportStream {
    private static let chunkSize = 32 * 1024
    private static let targetPageBytes = 1024 * 1024

    private struct Metadata: Encodable {
        let version: Int32 = 1
        let dimension: Int32
        let modelRevision: Int32
        let rowCount: Int32
        let freeRows: [Int32] = []
        let records: [DocumentStickerIndex.Record]
    }

    private final class Snapshot {
        let fd: Int32
        let length: Int
        private let sourceInfo: stat
        init(source: Int32, start: Int = 0, length requested: Int? = nil, limit: Int, cancelled: () -> Bool) throws {
            var info = stat()
            guard fstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size >= 0, start >= 0, start <= info.st_size else { throw DocumentStickerImportStreamError.invalid }
            let length = requested ?? (Int(info.st_size) - start)
            guard length >= 0, length <= limit, length <= Int(info.st_size) - start else { throw DocumentStickerImportStreamError.invalid }
            var template = Array(URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("telegram-sticker-import-XXXXXX").path.utf8CString)
            let file = mkstemp(&template)
            guard file >= 0 else { throw DocumentStickerImportStreamError.io }
            guard unlink(&template) == 0 else { close(file); throw DocumentStickerImportStreamError.io }
            guard fchmod(file, S_IRUSR | S_IWUSR) == 0 else { close(file); throw DocumentStickerImportStreamError.io }
            do {
                var offset = 0
                while offset < length {
                    if cancelled() { throw DocumentStickerImportStreamError.cancelled }
                    let count = min(DocumentStickerImportStream.chunkSize, length - offset)
                    var data = Data(count: count)
                    let readCount = data.withUnsafeMutableBytes { pread(source, $0.baseAddress, count, off_t(start + offset)) }
                    if readCount < 0 && errno == EINTR { continue }
                    guard readCount > 0 else { throw DocumentStickerImportStreamError.io }
                    var written = 0
                    try data.withUnsafeBytes { bytes in
                        while written < readCount {
                            let result = Darwin.write(file, bytes.baseAddress!.advanced(by: written), readCount - written)
                            if result < 0 && errno == EINTR { continue }
                            guard result > 0 else { throw DocumentStickerImportStreamError.io }
                            written += result
                        }
                    }
                    offset += readCount
                }
            } catch { close(file); throw error }
            fd = file
            self.length = length
            sourceInfo = info
        }

        func matches(source: Int32) -> Bool {
            var info = stat()
            return fstat(source, &info) == 0 && info.st_dev == sourceInfo.st_dev && info.st_ino == sourceInfo.st_ino &&
                info.st_size == sourceInfo.st_size && info.st_mtimespec.tv_sec == sourceInfo.st_mtimespec.tv_sec &&
                info.st_mtimespec.tv_nsec == sourceInfo.st_mtimespec.tv_nsec && info.st_ctimespec.tv_sec == sourceInfo.st_ctimespec.tv_sec &&
                info.st_ctimespec.tv_nsec == sourceInfo.st_ctimespec.tv_nsec
        }
        deinit { close(fd) }
    }

    private struct Scanner {
        let source: Snapshot
        let cancelled: () -> Bool
        let readChunk: (Int32, UnsafeMutableRawPointer?, Int, off_t) -> Int
        var offset = 0
        var buffer = Data()
        var bufferStart = 0

        mutating func peek() throws -> UInt8? {
            if offset >= source.length { return nil }
            if offset < bufferStart || offset >= bufferStart + buffer.count {
                if cancelled() { throw DocumentStickerImportStreamError.cancelled }
                bufferStart = offset
                let size = min(DocumentStickerImportStream.chunkSize, source.length - offset)
                var next = Data(count: size)
                var count: Int
                repeat {
                    count = next.withUnsafeMutableBytes { readChunk(source.fd, $0.baseAddress, size, off_t(offset)) }
                } while count < 0 && errno == EINTR
                guard count > 0 else { throw DocumentStickerImportStreamError.io }
                next.count = count
                buffer = next
            }
            return buffer[offset - bufferStart]
        }

        mutating func take() throws -> UInt8 {
            guard let value = try peek() else { throw DocumentStickerImportStreamError.invalid }
            offset += 1
            return value
        }

        mutating func whitespace() throws {
            while let byte = try peek(), byte == 32 || byte == 9 || byte == 10 || byte == 13 { offset += 1 }
        }

        mutating func expect(_ byte: UInt8) throws {
            try whitespace()
            guard try take() == byte else { throw DocumentStickerImportStreamError.invalid }
        }

        mutating func string(capture: Bool = true, limit: Int? = nil) throws -> String {
            try whitespace()
            guard try take() == 34 else { throw DocumentStickerImportStreamError.invalid }
            var raw = Data([34])
            var capturing = capture
            var units = 0
            func readByte() throws -> UInt8 {
                let byte = try take()
                if capturing {
                    if raw.count < 256 { raw.append(byte) }
                    else { capturing = false; raw.removeAll() }
                }
                return byte
            }
            func hex() throws -> UInt32 {
                var result: UInt32 = 0
                for _ in 0..<4 {
                    let byte = try readByte()
                    let digit: UInt32
                    switch byte {
                    case 48...57: digit = UInt32(byte - 48)
                    case 65...70: digit = UInt32(byte - 55)
                    case 97...102: digit = UInt32(byte - 87)
                    default: throw DocumentStickerImportStreamError.invalid
                    }
                    result = result * 16 + digit
                }
                return result
            }
            while true {
                let byte = try readByte()
                if byte == 34 { break }
                if byte == 92 {
                    let escape = try readByte()
                    if escape == 117 {
                        let code = try hex()
                        if (0xd800...0xdbff).contains(code) {
                            guard try readByte() == 92, try readByte() == 117, (0xdc00...0xdfff).contains(try hex()) else { throw DocumentStickerImportStreamError.invalid }
                            units += 2
                        } else {
                            guard !(0xdc00...0xdfff).contains(code) else { throw DocumentStickerImportStreamError.invalid }
                            units += 1
                        }
                    } else {
                        guard [34, 92, 47, 98, 102, 110, 114, 116].contains(escape) else { throw DocumentStickerImportStreamError.invalid }
                        units += 1
                    }
                } else if byte < 128 {
                    guard byte >= 32 else { throw DocumentStickerImportStreamError.invalid }
                    units += 1
                } else {
                    let count: Int
                    var scalar: UInt32
                    let minimum: UInt32
                    switch byte {
                    case 0xc2...0xdf: count = 1; scalar = UInt32(byte & 0x1f); minimum = 0x80
                    case 0xe0...0xef: count = 2; scalar = UInt32(byte & 0x0f); minimum = 0x800
                    case 0xf0...0xf4: count = 3; scalar = UInt32(byte & 0x07); minimum = 0x10000
                    default: throw DocumentStickerImportStreamError.invalid
                    }
                    for _ in 0..<count {
                        let next = try readByte()
                        guard (0x80...0xbf).contains(next) else { throw DocumentStickerImportStreamError.invalid }
                        scalar = (scalar << 6) | UInt32(next & 0x3f)
                    }
                    guard scalar >= minimum, scalar <= 0x10ffff, !(0xd800...0xdfff).contains(scalar) else { throw DocumentStickerImportStreamError.invalid }
                    units += scalar > 0xffff ? 2 : 1
                }
                if let limit, units > limit { throw DocumentStickerImportStreamError.invalid }
            }
            guard capturing else { return "" }
            guard let value = try? JSONDecoder().decode(String.self, from: raw) else { throw DocumentStickerImportStreamError.invalid }
            return value
        }

        mutating func number() throws {
            if try peek() == 45 { _ = try take() }
            guard let first = try peek() else { throw DocumentStickerImportStreamError.invalid }
            if first == 48 { _ = try take(); if let next = try peek(), (48...57).contains(next) { throw DocumentStickerImportStreamError.invalid } }
            else {
                guard (49...57).contains(first) else { throw DocumentStickerImportStreamError.invalid }
                while let byte = try peek(), (48...57).contains(byte) { _ = try take() }
            }
            if try peek() == 46 {
                _ = try take()
                guard let byte = try peek(), (48...57).contains(byte) else { throw DocumentStickerImportStreamError.invalid }
                while let byte = try peek(), (48...57).contains(byte) { _ = try take() }
            }
            if let byte = try peek(), byte == 101 || byte == 69 {
                _ = try take()
                if let sign = try peek(), sign == 43 || sign == 45 { _ = try take() }
                guard let digit = try peek(), (48...57).contains(digit) else { throw DocumentStickerImportStreamError.invalid }
                while let digit = try peek(), (48...57).contains(digit) { _ = try take() }
            }
        }

        mutating func value(depth: Int = 0) throws {
            guard depth <= 256 else { throw DocumentStickerImportStreamError.invalid }
            try whitespace()
            guard let first = try peek() else { throw DocumentStickerImportStreamError.invalid }
            if first == 34 { _ = try string(capture: false); return }
            if first == 123 || first == 91 {
                let object = first == 123
                _ = try take()
                try whitespace()
                let end: UInt8 = object ? 125 : 93
                if try peek() == end { _ = try take(); return }
                while true {
                    if object { _ = try string(capture: false); try expect(58) }
                    try value(depth: depth + 1)
                    try whitespace()
                    let separator = try take()
                    if separator == end { return }
                    guard separator == 44 else { throw DocumentStickerImportStreamError.invalid }
                }
            }
            if first == 45 || (48...57).contains(first) { try number(); return }
            let literal: [UInt8]
            switch first {
            case 116: literal = Array("true".utf8)
            case 102: literal = Array("false".utf8)
            case 110: literal = Array("null".utf8)
            default: throw DocumentStickerImportStreamError.invalid
            }
            for byte in literal { guard try take() == byte else { throw DocumentStickerImportStreamError.invalid } }
        }

        mutating func fileID() throws -> Data {
            try expect(123)
            var output = Data([123])
            var seen = Set<String>()
            try whitespace()
            if try peek() == 125 { _ = try take(); output.append(125); return output }
            while true {
                let key = try string()
                try expect(58)
                try whitespace()
                let start = offset
                try value()
                if key == "namespace" || key == "id" {
                    guard seen.insert(key).inserted, offset - start <= 32 else { throw DocumentStickerImportStreamError.invalid }
                    if output.count > 1 { output.append(44) }
                    output.append(Data("\"\(key)\":".utf8))
                    output.append(try DocumentStickerImportStream.read(source.fd, range: start..<offset, limit: 32))
                }
                try whitespace()
                let separator = try take()
                if separator == 125 { break }
                guard separator == 44 else { throw DocumentStickerImportStreamError.invalid }
            }
            output.append(125)
            return output
        }

        mutating func tags() throws {
            try expect(91)
            try whitespace()
            if try peek() == 93 { _ = try take(); return }
            var count = 0
            while true {
                count += 1
                guard count <= 192 else { throw DocumentStickerImportStreamError.invalid }
                _ = try string(capture: false, limit: 8192)
                try whitespace()
                let separator = try take()
                if separator == 93 { return }
                guard separator == 44 else { throw DocumentStickerImportStreamError.invalid }
            }
        }

        mutating func record() throws -> Data {
            try expect(123)
            var output = Data([123])
            var seen = Set<String>()
            try whitespace()
            if try peek() == 125 { _ = try take(); output.append(125); return output }
            let allowed = Set(["fileId", "captionPrimary", "captionEnglish", "tags", "hasText", "primaryLanguage", "revision", "timestamp", "primaryRow", "englishRow"])
            while true {
                let key = try string()
                try expect(58)
                try whitespace()
                let start = offset
                var replacement: Data?
                if allowed.contains(key) {
                    guard seen.insert(key).inserted else { throw DocumentStickerImportStreamError.invalid }
                    if key == "fileId" { replacement = try fileID() }
                    else if key == "tags" { try tags() }
                    else if key == "captionPrimary" || key == "captionEnglish" { _ = try string(capture: false, limit: 4096) }
                    else { try value() }
                    let length = offset - start
                    let limit = key == "tags" ? DocumentStickerPageLimits.maximumBytes : (key == "captionPrimary" || key == "captionEnglish" ? 4096 * 6 + 2 : key == "primaryLanguage" ? 64 * 6 + 2 : 256)
                    if replacement == nil && length <= limit { replacement = try DocumentStickerImportStream.read(source.fd, range: start..<offset, limit: limit) }
                    if let replacement {
                        if output.count > 1 { output.append(44) }
                        output.append(Data("\"\(key)\":".utf8))
                        output.append(replacement)
                    }
                } else { try value() }
                try whitespace()
                let separator = try take()
                if separator == 125 { break }
                guard separator == 44 else { throw DocumentStickerImportStreamError.invalid }
            }
            output.append(125)
            return output
        }

        mutating func rangesAndShape() throws -> (Int32, Int32, Int32, [Range<Int>]) {
            try expect(123)
            var numbers: [String: Int32] = [:]
            var ranges: [Range<Int>]?
            try whitespace()
            guard try peek() != 125 else { throw DocumentStickerImportStreamError.invalid }
            while true {
                let key = try string()
                try expect(58)
                if ["version", "dimension", "modelRevision", "rowCount"].contains(key) {
                    guard numbers[key] == nil else { throw DocumentStickerImportStreamError.invalid }
                    try whitespace()
                    let start = offset
                    try number()
                    let bytes = try DocumentStickerImportStream.read(source.fd, range: start..<offset, limit: 32)
                    guard let number = try? JSONDecoder().decode(Int32.self, from: bytes) else { throw DocumentStickerImportStreamError.invalid }
                    numbers[key] = number
                } else if key == "records" {
                    guard ranges == nil else { throw DocumentStickerImportStreamError.invalid }
                    try expect(91)
                    var entries: [Range<Int>] = []
                    try whitespace()
                    if try peek() == 93 { _ = try take() }
                    else {
                        while true {
                            try whitespace()
                            let start = offset
                            _ = try record()
                            entries.append(start..<offset)
                            guard entries.count <= DocumentStickerPageLimits.maximumRecords else { throw DocumentStickerImportStreamError.invalid }
                            try whitespace()
                            let separator = try take()
                            if separator == 93 { break }
                            guard separator == 44 else { throw DocumentStickerImportStreamError.invalid }
                        }
                    }
                    ranges = entries
                } else { try value() }
                try whitespace()
                let separator = try take()
                if separator == 125 { break }
                guard separator == 44 else { throw DocumentStickerImportStreamError.invalid }
            }
            try whitespace()
            guard try peek() == nil, numbers["version"] == 1,
                  let dimension = numbers["dimension"], let revision = numbers["modelRevision"], let rows = numbers["rowCount"], let ranges,
                  (0...2048).contains(dimension), revision >= 0, (0...Int32(DocumentStickerPageLimits.maximumRecords * 2)).contains(rows),
                  (dimension == 0) == (revision == 0), dimension > 0 || rows == 0 else { throw DocumentStickerImportStreamError.invalid }
            return (dimension, revision, rows, ranges)
        }
    }

    private static func read(_ fd: Int32, range: Range<Int>, limit: Int) throws -> Data {
        guard range.lowerBound >= 0, range.count <= limit else { throw DocumentStickerImportStreamError.invalid }
        var data = Data(count: range.count)
        var offset = 0
        try data.withUnsafeMutableBytes { bytes in
            while offset < bytes.count {
                let amount = pread(fd, bytes.baseAddress!.advanced(by: offset), min(chunkSize, bytes.count - offset), off_t(range.lowerBound + offset))
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw DocumentStickerImportStreamError.io }
                offset += amount
            }
        }
        return data
    }

    static func parse(metadata: Int32, vectors: Int32, monolithic: Bool = false, cancelled: @escaping () -> Bool, scannerRead: @escaping (Int32, UnsafeMutableRawPointer?, Int, off_t) -> Int = { pread($0, $1, $2, $3) }, emit: (Data) throws -> Void) throws {
        let metadataCopy: Snapshot
        let vectorCopy: Snapshot
        if monolithic {
            let whole = try Snapshot(source: metadata, limit: DocumentLimits.maximumInputBytes, cancelled: cancelled)
            guard whole.length >= 5, whole.matches(source: metadata) else { throw DocumentStickerImportStreamError.invalid }
            let header = try read(whole.fd, range: 0..<4, limit: 4)
            let length = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard length > 0, length <= DocumentStickerIndexWire.maximumMetadataBytes, length <= whole.length - 4 else { throw DocumentStickerImportStreamError.invalid }
            metadataCopy = try Snapshot(source: whole.fd, start: 4, length: length, limit: DocumentStickerIndexWire.maximumMetadataBytes, cancelled: cancelled)
            vectorCopy = try Snapshot(source: whole.fd, start: 4 + length, limit: DocumentLimits.maximumInputBytes - length - 4, cancelled: cancelled)
            guard metadataCopy.matches(source: whole.fd), vectorCopy.matches(source: whole.fd) else { throw DocumentStickerImportStreamError.invalid }
        } else {
            metadataCopy = try Snapshot(source: metadata, limit: DocumentStickerIndexWire.maximumMetadataBytes, cancelled: cancelled)
            vectorCopy = try Snapshot(source: vectors, limit: DocumentLimits.maximumInputBytes - metadataCopy.length - 4, cancelled: cancelled)
            guard metadataCopy.matches(source: metadata), vectorCopy.matches(source: vectors) else { throw DocumentStickerImportStreamError.invalid }
        }
        var scanner = Scanner(source: metadataCopy, cancelled: cancelled, readChunk: scannerRead)
        let (dimension, revision, rows, ranges) = try scanner.rangesAndShape()
        let rowBytes = Int(dimension) * MemoryLayout<Float>.size
        guard vectorCopy.length == Int(rows) * rowBytes else { throw DocumentStickerImportStreamError.invalid }
        var vectorPosition = 0
        while vectorPosition < vectorCopy.length {
            if cancelled() { throw DocumentStickerImportStreamError.cancelled }
            let end = min(vectorPosition + chunkSize, vectorCopy.length)
            let chunk = try read(vectorCopy.fd, range: vectorPosition..<end, limit: chunkSize)
            guard chunk.withUnsafeBytes({ bytes in
                stride(from: 0, to: bytes.count, by: 4).allSatisfy { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))).isFinite }
            }) else { throw DocumentStickerImportStreamError.invalid }
            vectorPosition = end
        }
        if ranges.isEmpty {
            guard !cancelled() else { throw DocumentStickerImportStreamError.cancelled }
            let metadata = try JSONEncoder().encode(Metadata(dimension: dimension, modelRevision: revision, rowCount: 0, records: []))
            guard let page = DocumentStickerIndexWire.request(metadata: metadata, vectors: Data()) else { throw DocumentStickerImportStreamError.invalid }
            try emit(page)
            return
        }
        var ids = Set<DocumentStickerIndex.Record.FileID>()
        var records: [DocumentStickerIndex.Record] = []
        var pageVectors = Data()
        var pageEstimate = 0
        func flush() throws {
            guard !records.isEmpty else { return }
            let metadata = try JSONEncoder().encode(Metadata(dimension: dimension, modelRevision: revision, rowCount: Int32(pageVectors.count / max(rowBytes, 1)), records: records))
            guard let page = DocumentStickerIndexWire.request(metadata: metadata, vectors: pageVectors), page.count <= DocumentStickerPageLimits.maximumBytes else { throw DocumentStickerImportStreamError.invalid }
            try emit(page)
            records.removeAll(keepingCapacity: false)
            pageVectors = Data()
            pageEstimate = 0
        }
        for range in ranges {
            if cancelled() { throw DocumentStickerImportStreamError.cancelled }
            var recordScanner = Scanner(source: metadataCopy, cancelled: cancelled, readChunk: scannerRead, offset: range.lowerBound)
            let raw = try recordScanner.record()
            guard recordScanner.offset == range.upperBound else { throw DocumentStickerImportStreamError.invalid }
            guard let record = try? JSONDecoder().decode(DocumentStickerIndex.Record.self, from: raw),
                  ids.insert(record.fileId).inserted, record.revision > 0,
                  record.captionPrimary.utf16.prefix(4097).count <= 4096,
                  record.captionEnglish.utf16.prefix(4097).count <= 4096,
                  record.tags.count <= 192, record.tags.allSatisfy({ $0.utf16.prefix(8193).count <= 8192 }),
                  (-1..<rows).contains(record.primaryRow), (-1..<rows).contains(record.englishRow) else { throw DocumentStickerImportStreamError.invalid }
            let vectorCount = (record.primaryRow >= 0 ? 1 : 0) + (record.englishRow >= 0 ? 1 : 0)
            let encoded = try JSONEncoder().encode(record)
            let estimate = encoded.count + vectorCount * rowBytes + 64
            if !records.isEmpty && pageEstimate + estimate > targetPageBytes { try flush() }
            func appendRow(_ row: Int32) throws -> Int32 {
                guard row >= 0 else { return -1 }
                guard rowBytes > 0 else { throw DocumentStickerImportStreamError.invalid }
                let output = Int32(pageVectors.count / rowBytes)
                let start = Int(row) * rowBytes
                pageVectors.append(try read(vectorCopy.fd, range: start..<(start + rowBytes), limit: 2048 * 4))
                return output
            }
            let primary = try appendRow(record.primaryRow)
            let english = try appendRow(record.englishRow)
            records.append(DocumentStickerIndex.Record(copying: record, primaryRow: primary, englishRow: english))
            pageEstimate += estimate
        }
        if cancelled() { throw DocumentStickerImportStreamError.cancelled }
        try flush()
    }
}
