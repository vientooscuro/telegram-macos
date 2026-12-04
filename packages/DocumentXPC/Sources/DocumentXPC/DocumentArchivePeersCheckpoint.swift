import Foundation

public struct DocumentArchivePeersScope: Codable, Equatable {
    public let profile: String
    public let accountRecord: Int64
    public let user: Int64
    public let sourceIdentity: Data
    public init(profile: String, accountRecord: Int64, user: Int64, sourceIdentity: Data) {
        self.profile = profile; self.accountRecord = accountRecord; self.user = user; self.sourceIdentity = sourceIdentity
    }
}

public struct DocumentArchivePeersCheckpoint: Codable, Equatable {
    public let scope: DocumentArchivePeersScope
    public let cursor: String?
    public let generation: UInt64
    public let scanning: Bool
    public let pending: [String]
    public let retained: [String]
    public let confirmed: [Int64]
    public init(scope: DocumentArchivePeersScope, cursor: String?, generation: UInt64, scanning: Bool, pending: [String], retained: [String], confirmed: [Int64]) {
        self.scope = scope; self.cursor = cursor; self.generation = generation; self.scanning = scanning
        self.pending = pending; self.retained = retained; self.confirmed = confirmed
    }
    public var isValid: Bool {
        func token(_ value: String, length: Int? = nil) -> Bool {
            let bytes = value.utf8
            return !bytes.isEmpty && bytes.count <= 256 && (length.map { bytes.count == $0 } ?? true) && bytes.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }
        return !scope.profile.isEmpty && scope.profile.utf8.count <= 256 && scope.user > 0 && scope.sourceIdentity.count == 32
            && (cursor.map { token($0) } ?? true) && (scanning || cursor == nil) && (scanning || retained.isEmpty)
            && pending.count <= 100 && retained.count <= 1000 && confirmed.count <= 1000
            && pending.allSatisfy { token($0, length: 34) } && retained.allSatisfy { token($0, length: 34) }
            && Set(pending).count == pending.count && Set(retained).count == retained.count
            && Set(confirmed).count == confirmed.count && confirmed.allSatisfy { $0 != 0 && $0 != Int64.min }
    }
}

public enum DocumentArchivePeersCheckpointWire {
    public static let maximumInputBytes = 128 * 1024
    private static let magic = Data([68, 79, 67, 65, 80, 67, 75, 1])
    public static func encode(_ value: DocumentArchivePeersCheckpoint) -> Data? {
        guard value.isValid else { return nil }
        var writer = DocumentWireWriter(data: magic)
        func write64(_ bits: UInt64) { writer.integer(Int(UInt32(truncatingIfNeeded: bits))); writer.integer(Int(bits >> 32)) }
        writer.string(value.scope.profile); write64(UInt64(bitPattern: value.scope.accountRecord)); write64(UInt64(bitPattern: value.scope.user)); writer.content(value.scope.sourceIdentity)
        writer.string(value.cursor ?? ""); write64(value.generation); writer.integer(value.scanning ? 1 : 0)
        writer.integer(value.pending.count); for token in value.pending { writer.string(token) }
        writer.integer(value.retained.count); for token in value.retained { writer.string(token) }
        writer.integer(value.confirmed.count); for peer in value.confirmed { write64(UInt64(bitPattern: peer)) }
        return writer.data.count <= maximumInputBytes ? writer.data : nil
    }
    public static func decode(_ data: Data) -> DocumentArchivePeersCheckpoint? {
        guard data.count <= maximumInputBytes, data.starts(with: magic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            func read64() throws -> UInt64 { let low = UInt64(try reader.integer()); return (UInt64(try reader.integer()) << 32) | low }
            let profile = try reader.string(limit: 256); let record = Int64(bitPattern: try read64()); let user = Int64(bitPattern: try read64())
            let identity = try reader.content(limit: 32); let cursor = try reader.string(limit: 256); let generation = try read64(); let scan = try reader.integer()
            guard scan <= 1 else { throw DocumentWireError.invalid }
            let pendingCount = try reader.integer(); guard pendingCount <= 100 else { throw DocumentWireError.invalid }
            var pending: [String] = []; for _ in 0..<pendingCount { pending.append(try reader.string(limit: 34)) }
            let retainedCount = try reader.integer(); guard retainedCount <= 1000 else { throw DocumentWireError.invalid }
            var retained: [String] = []; for _ in 0..<retainedCount { retained.append(try reader.string(limit: 34)) }
            let confirmedCount = try reader.integer(); guard confirmedCount <= 1000 else { throw DocumentWireError.invalid }
            var confirmed: [Int64] = []; for _ in 0..<confirmedCount { confirmed.append(Int64(bitPattern: try read64())) }
            let scope = DocumentArchivePeersScope(profile: profile, accountRecord: record, user: user, sourceIdentity: identity)
            let value = DocumentArchivePeersCheckpoint(scope: scope, cursor: cursor.isEmpty ? nil : cursor, generation: generation, scanning: scan == 1, pending: pending, retained: retained, confirmed: confirmed)
            guard reader.offset == data.count, value.isValid else { throw DocumentWireError.invalid }; return value
        }
    }
}

public extension DocumentClient {
    @discardableResult
    func parseArchivePeersCheckpoint(data: Data, completion: @escaping (DocumentArchivePeersCheckpoint?) -> Void) -> DocumentCancellation {
        parseNativeValue(data: data, kind: .archivePeersCheckpoint, decode: DocumentArchivePeersCheckpointWire.decode, completion: completion)
    }
}
