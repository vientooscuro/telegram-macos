import Darwin
import DocumentXPC
import Foundation

struct PanelStickerJSONLInbox {
    enum Status: UInt8 {
        case interrupted = 0
        case completed = 1
        case failed = 2
        case uncertain = 3
        case started = 4
        case noMatches = 5
        case modelUnavailable = 6
    }

    final class Lease {
        private let descriptor: Int32
        init(_ descriptor: Int32) { self.descriptor = descriptor }
        deinit { flock(descriptor, LOCK_UN); close(descriptor) }
    }

    func acquire() throws -> Lease? {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let descriptor = open(root.appendingPathComponent(".lease").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(descriptor)
            if error == EWOULDBLOCK || error == EAGAIN { return nil }
            throw CocoaError(.fileWriteUnknown)
        }
        return Lease(descriptor)
    }

    struct Receipt {
        let status: Status
        let imported: Int
        let rejected: Int
        let unmatched: Int
    }

    static func matchesReceipt(source: DocumentStickerJSONLIdentity, current: DocumentStickerJSONLIdentity) -> Bool {
        source == current
    }

    static func terminalStatus(imported: Int, completed: Bool, uncertain: Bool, cancelled: Bool, modelUnavailable: Bool = false) -> Status {
        if uncertain { return .uncertain }
        if cancelled { return .interrupted }
        if modelUnavailable { return .modelUnavailable }
        if completed { return imported == 0 ? .noMatches : .completed }
        return .failed
    }

    let root: URL

    private func path(_ identity: DocumentStickerJSONLIdentity) -> String {
        let fields: [Int64] = [Int64(bitPattern: identity.device), Int64(bitPattern: identity.inode), identity.size, identity.modifiedSeconds, identity.modifiedNanoseconds, identity.changedSeconds, identity.changedNanoseconds]
        return root.appendingPathComponent(fields.map { String(UInt64(bitPattern: $0), radix: 16) }.joined(separator: "-")).path
    }

    func begin(_ identity: DocumentStickerJSONLIdentity) throws -> Status {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let descriptor = open(path(identity), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        if descriptor < 0 {
            guard errno == EEXIST else { throw CocoaError(.fileWriteUnknown) }
            return try status(identity).status
        }
        defer { close(descriptor) }
        var value = Status.interrupted.rawValue
        guard write(descriptor, &value, 1) == 1, fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return .started
    }

    func status(_ identity: DocumentStickerJSONLIdentity) throws -> Receipt {
        let descriptor = open(path(identity), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(descriptor) }
        var bytes = [UInt8](repeating: 0, count: 25)
        let count = read(descriptor, &bytes, bytes.count)
        if count == 0 { return Receipt(status: .interrupted, imported: 0, rejected: 0, unmatched: 0) }
        guard count >= 1, let state = Status(rawValue: bytes[0]), state != .started else { throw CocoaError(.fileReadCorruptFile) }
        if count < 25 {
            guard state == .interrupted else { throw CocoaError(.fileReadCorruptFile) }
            return Receipt(status: state, imported: 0, rejected: 0, unmatched: 0)
        }
        func number(_ offset: Int) throws -> Int {
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (8 * i) }
            guard value <= UInt64(Int.max) else { throw CocoaError(.fileReadCorruptFile) }
            return Int(value)
        }
        return try Receipt(status: state, imported: number(1), rejected: number(9), unmatched: number(17))
    }

    func interrupt(_ identity: DocumentStickerJSONLIdentity) throws {
        let descriptor = open(path(identity), O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        var value = Status.interrupted.rawValue
        guard pwrite(descriptor, &value, 1, 0) == 1, fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func finish(_ identity: DocumentStickerJSONLIdentity, status: Status, imported: Int = 0, rejected: Int = 0, unmatched: Int = 0) throws {
        guard status != .started, imported >= 0, rejected >= 0, unmatched >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let descriptor = open(path(identity), O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        var counts: [UInt8] = []
        for number in [imported, rejected, unmatched] {
            let value = UInt64(number)
            for i in 0..<8 { counts.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        guard counts.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, $0.count, 1) }) == counts.count, fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
        var value = status.rawValue
        guard pwrite(descriptor, &value, 1, 0) == 1, fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
