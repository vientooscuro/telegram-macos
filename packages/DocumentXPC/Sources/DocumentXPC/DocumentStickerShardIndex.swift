import Foundation

public struct DocumentStickerShardIndex: Codable {
    public let shards: [DocumentStickerIndex?]

    public init(shards: [DocumentStickerIndex?]) { self.shards = shards }

    public var isValid: Bool {
        guard shards.count == DocumentStickerShardWire.shardCount else { return false }
        var ids = Set<DocumentStickerIndex.Record.FileID>()
        var shape: (Int32, Int32)?
        for (position, shard) in shards.enumerated() {
            guard let shard else { continue }
            guard shard.isValid else { return false }
            if let shape, shape != (shard.dimension, shard.modelRevision) { return false }
            shape = (shard.dimension, shard.modelRevision)
            for record in shard.records {
                guard DocumentStickerShardWire.position(namespace: record.fileId.namespace, id: record.fileId.id) == position,
                      ids.insert(record.fileId).inserted, ids.count <= 12000 else { return false }
            }
        }
        return true
    }
}

public struct DocumentStickerShardPart: Codable {
    public let position: Int
    public let index: DocumentStickerIndex?

    public init(position: Int, index: DocumentStickerIndex?) {
        self.position = position
        self.index = index
    }

    public var isValid: Bool {
        guard (0..<DocumentStickerShardWire.shardCount).contains(position) else { return false }
        guard let index else { return true }
        return index.isValid && index.records.allSatisfy { DocumentStickerShardWire.position(namespace: $0.fileId.namespace, id: $0.fileId.id) == position }
    }
}

public enum DocumentStickerShardWire {
    public static let shardCount = 64
    public static let manifestBytes = 8 + shardCount * 36
    public static let maximumShardBytes = 4 * 1024 * 1024

    public static func partRequest(manifest: Data, position: Int, shard: Data?) -> Data? {
        guard manifest.count == manifestBytes, (0..<shardCount).contains(position), (shard?.count ?? 0) <= maximumShardBytes else { return nil }
        var result = manifest
        var value = UInt32(position).littleEndian
        withUnsafeBytes(of: &value) { result.append(contentsOf: $0) }
        if let shard { result.append(shard) }
        return result
    }

    public static func position(namespace: Int32, id: Int64) -> Int {
        var value = UInt64(bitPattern: id) ^ UInt64(UInt32(bitPattern: namespace))
        value ^= value >> 33
        value &*= 0xff51afd7ed558ccd
        value ^= value >> 33
        return Int(value % UInt64(shardCount))
    }

    public static func request(manifest: Data, shards: [Data?]) -> Data? {
        guard manifest.count == manifestBytes, shards.count == shardCount else { return nil }
        var result = manifest
        for shard in shards {
            guard let shard else { continue }
            guard shard.count <= DocumentLimits.maximumInputBytes - result.count else { return nil }
            result.append(shard)
        }
        return result
    }
}

public extension DocumentClient {
    @discardableResult
    func parseStickerShard(manifest: Data, position: Int, shard: Data?, completion: @escaping (DocumentStickerShardPart?) -> Void) -> DocumentCancellation? {
        guard let request = DocumentStickerShardWire.partRequest(manifest: manifest, position: position, shard: shard) else {
            completion(nil)
            return nil
        }
        return parseNativeValue(data: request, kind: .stickerShardPart, decode: { data in
            guard let part = DocumentWire.decode(DocumentStickerShardPart.self, data: data), part.isValid, part.position == position else { return nil }
            return part
        }, completion: completion)
    }

    @discardableResult
    func parseStickerShards(manifest: Data, shards: [Data?], completion: @escaping (DocumentStickerShardIndex?) -> Void) -> DocumentCancellation? {
        guard let request = DocumentStickerShardWire.request(manifest: manifest, shards: shards) else {
            completion(nil)
            return nil
        }
        return parseNativeValue(data: request, kind: .stickerShardIndex, decode: { data in
            guard let index = DocumentWire.decode(DocumentStickerShardIndex.self, data: data), index.isValid else { return nil }
            return index
        }, completion: completion)
    }
}
