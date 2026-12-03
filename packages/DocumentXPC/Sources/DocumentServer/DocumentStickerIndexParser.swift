import Foundation
import DocumentXPC

enum DocumentStickerIndexParser {
    private struct Index: Decodable {
        let version: Int32
        let dimension: Int32
        let modelRevision: Int32
        let rowCount: Int32
        let records: [DocumentStickerIndex.Record]
    }

    static func parse(_ data: Data) -> Data? {
        guard let parts = DocumentStickerIndexWire.parts(data),
              let source = try? JSONDecoder().decode(Index.self, from: parts.metadata), source.version == 1 else { return nil }
        let parsed = DocumentStickerIndex(dimension: source.dimension, modelRevision: source.modelRevision, rowCount: source.rowCount, records: source.records, vectors: parts.vectors)
        guard parsed.isValid, vectorsAreFinite(parsed.vectors) else { return nil }
        return DocumentWire.encode(parsed)
    }

    private static func vectorsAreFinite(_ vectors: Data) -> Bool {
        vectors.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: MemoryLayout<UInt32>.size).allSatisfy { offset in
                let value = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                return Float(bitPattern: UInt32(littleEndian: value)).isFinite
            }
        }
    }
}
