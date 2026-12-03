import CommonCrypto
import Darwin
import DocumentXPC
import Foundation

enum DocumentStickerImportFileParser {
    static func parse(metadata: Int32, vectors: Int32, output: Int32, monolithic: Bool, cancelled: @escaping () -> Bool) -> Data? {
        var info = stat()
        guard fstat(output, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 0, info.st_size == 0,
              fcntl(output, F_GETFL) & O_ACCMODE == O_RDWR else { return nil }
        var pages: [DocumentStickerPageManifest.Page] = []
        var offset = 0
        do {
            try DocumentStickerImportStream.parse(metadata: metadata, vectors: vectors, monolithic: monolithic, cancelled: cancelled) { bytes in
                guard pages.count < 12000, bytes.count <= 256 * 1024 * 1024 - offset else { throw DocumentStickerImportStreamError.invalid }
                var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
                bytes.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &digest) }
                var written = 0
                try bytes.withUnsafeBytes { pointer in
                    while written < pointer.count {
                        if cancelled() { throw DocumentStickerImportStreamError.cancelled }
                        let count = pwrite(output, pointer.baseAddress!.advanced(by: written), min(32 * 1024, pointer.count - written), off_t(offset + written))
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw DocumentStickerImportStreamError.io }
                        written += count
                    }
                }
                offset += bytes.count
                pages.append(.init(length: bytes.count, digest: Data(digest)))
            }
            guard !cancelled(), let reply = DocumentWire.encode(DocumentStickerPageManifest(pages: pages)) else { throw DocumentStickerImportStreamError.cancelled }
            return reply
        } catch {
            _ = ftruncate(output, 0)
            return nil
        }
    }
}
