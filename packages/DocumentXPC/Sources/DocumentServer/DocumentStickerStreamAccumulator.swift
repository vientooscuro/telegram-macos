import CommonCrypto
import DocumentXPC
import Foundation

final class DocumentStickerStreamAccumulator {
    static let maximumChunkBytes = 1024 * 1024

    private let length: Int
    private let digest: Data
    private var bytes = Data()
    private var hash = CC_SHA256_CTX()
    private var closed = false

    init?(length: Int, digest: Data) {
        guard (5...DocumentStickerPageLimits.maximumBytes).contains(length), digest.count == Int(CC_SHA256_DIGEST_LENGTH) else { return nil }
        self.length = length
        self.digest = digest
        CC_SHA256_Init(&hash)
    }

    func append(_ chunk: Data) -> Bool {
        guard !closed, !chunk.isEmpty, chunk.count <= Self.maximumChunkBytes, chunk.count <= length - bytes.count else {
            cancel()
            return false
        }
        chunk.withUnsafeBytes { _ = CC_SHA256_Update(&hash, $0.baseAddress, CC_LONG($0.count)) }
        bytes.append(chunk)
        return true
    }

    func finish() -> DocumentStickerIndex? {
        guard !closed else { return nil }
        closed = true
        guard bytes.count == length else { bytes.removeAll(); return nil }
        var calculated = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&calculated, &hash)
        guard Data(calculated) == digest,
              let reply = DocumentStickerIndexParser.parse(bytes),
              let result = DocumentWire.decode(DocumentStickerIndex.self, data: reply) else {
            bytes.removeAll()
            return nil
        }
        bytes.removeAll()
        return result
    }

    func cancel() {
        closed = true
        bytes.removeAll()
    }
}
