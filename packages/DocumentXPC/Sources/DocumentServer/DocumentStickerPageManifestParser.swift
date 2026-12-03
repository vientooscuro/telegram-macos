import DocumentXPC
import Foundation

enum DocumentStickerPageManifestParser {
    static func parse(_ bytes: Data) -> Data? {
        guard bytes.count >= 12, bytes.prefix(8) == Data("TSPAGE2\0".utf8) else { return nil }
        let count = bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
        guard count <= 12000, bytes.count == 12 + count * 36 else { return nil }
        var pages: [DocumentStickerPageManifest.Page] = []
        pages.reserveCapacity(count)
        for position in 0..<count {
            let offset = 12 + position * 36
            let length = bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
            pages.append(.init(length: length, digest: bytes.subdata(in: (offset + 4)..<(offset + 36))))
        }
        let result = DocumentStickerPageManifest(pages: pages)
        guard result.isValid else { return nil }
        return DocumentWire.encode(result)
    }
}
