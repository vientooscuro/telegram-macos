#if canImport(CommonCrypto)
import CommonCrypto
#else
import ContentDigest
#endif
import DocumentXPC
import Foundation

enum DocumentStickerShardParser {
    private static func digest(_ data: Data) -> Data {
        #if canImport(CommonCrypto)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = CC_SHA256(Array(data), CC_LONG(data.count), &digest)
        return Data(digest)
        #else
        return Data(SHA256Digest.hash(data))
        #endif
    }

    static func parsePart(_ data: Data) -> Data? {
        let header = DocumentStickerShardWire.manifestBytes
        guard data.count >= header + 4, data.count <= header + 4 + DocumentStickerShardWire.maximumShardBytes,
              data.prefix(8) == Data("TSHARD1\0".utf8) else { return nil }
        let position = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: header, as: UInt32.self))) }
        guard (0..<DocumentStickerShardWire.shardCount).contains(position) else { return nil }
        let manifestOffset = 8 + position * 36
        let expectedLength = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: manifestOffset, as: UInt32.self))) }
        let shard = data.subdata(in: (header + 4)..<data.count)
        guard shard.count == expectedLength else { return nil }
        let expectedDigest = data.subdata(in: (manifestOffset + 4)..<(manifestOffset + 36))
        guard expectedDigest == digest(shard) else { return nil }
        let index: DocumentStickerIndex?
        if shard.isEmpty {
            index = nil
        } else {
            guard let decoded = DocumentStickerIndexParser.parse(shard),
                  let value = DocumentWire.decode(DocumentStickerIndex.self, data: decoded) else { return nil }
            index = value
        }
        let result = DocumentStickerShardPart(position: position, index: index)
        guard result.isValid, let encoded = DocumentWire.encode(result), encoded.count <= DocumentLimits.maximumReplyBytes else { return nil }
        return encoded
    }

    static func parse(_ data: Data) -> Data? {
        guard data.count >= DocumentStickerShardWire.manifestBytes,
              data.prefix(8) == Data("TSHARD1\0".utf8) else { return nil }
        var offset = DocumentStickerShardWire.manifestBytes
        var shards: [DocumentStickerIndex?] = []
        for position in 0..<DocumentStickerShardWire.shardCount {
            let manifestOffset = 8 + position * 36
            let length: Int = data.withUnsafeBytes { bytes in
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: manifestOffset, as: UInt32.self)))
            }
            guard length <= data.count - offset else { return nil }
            let shard = data.subdata(in: offset..<(offset + length))
            offset += length
            let expected = data.subdata(in: (manifestOffset + 4)..<(manifestOffset + 36))
            guard expected == digest(shard) else { return nil }
            if shard.isEmpty {
                shards.append(nil)
            } else {
                guard let decoded = DocumentStickerIndexParser.parse(shard),
                      let index = DocumentWire.decode(DocumentStickerIndex.self, data: decoded) else { return nil }
                shards.append(index)
            }
        }
        guard offset == data.count else { return nil }
        let index = DocumentStickerShardIndex(shards: shards)
        guard index.isValid, let encoded = DocumentWire.encode(index), encoded.count <= DocumentLimits.maximumReplyBytes else { return nil }
        return encoded
    }
}
