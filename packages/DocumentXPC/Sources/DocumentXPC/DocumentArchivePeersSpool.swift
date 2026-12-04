import Foundation

public enum DocumentArchivePeersSpoolWire {
    public static let maximumInputBytes = 8192
    private static let magic = Data([68, 79, 67, 83, 80, 79, 79, 1])
    public static func encode(_ peers: [Int64]) -> Data? {
        guard peers.count <= 100, Set(peers).count == peers.count, peers.allSatisfy({ $0 != 0 && $0 != Int64.min }) else { return nil }
        var writer = DocumentWireWriter(data: magic)
        writer.integer(peers.count)
        for peer in peers {
            let bits = UInt64(bitPattern: peer)
            writer.integer(Int(UInt32(truncatingIfNeeded: bits)))
            writer.integer(Int(bits >> 32))
        }
        return writer.data
    }
    public static func decode(_ data: Data) -> [Int64]? {
        guard data.count <= 812, data.starts(with: magic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let count = try reader.integer()
            guard count <= 100 else { throw DocumentWireError.invalid }
            var peers: [Int64] = []
            for _ in 0..<count {
                let low = UInt64(try reader.integer()), high = UInt64(try reader.integer())
                peers.append(Int64(bitPattern: (high << 32) | low))
            }
            guard reader.offset == data.count, encode(peers) != nil else { throw DocumentWireError.invalid }
            return peers
        }
    }
}

public extension DocumentClient {
    @discardableResult
    func parseArchivePeersSpool(data: Data, completion: @escaping ([Int64]?) -> Void) -> DocumentCancellation {
        parseNativeValue(data: data, kind: .archivePeersSpool, decode: DocumentArchivePeersSpoolWire.decode, completion: completion)
    }
}
