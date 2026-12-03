import CommonCrypto
import Darwin
import Foundation

public final class DocumentStickerImportOutput {
    public let manifest: DocumentStickerPageManifest
    private let file: FileHandle
    private let offsets: [Int]

    init?(file: FileHandle, manifest: DocumentStickerPageManifest) {
        guard manifest.isValid else { return nil }
        var offsets: [Int] = []
        var total = 0
        for page in manifest.pages { offsets.append(total); total += page.length }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 0, info.st_size == off_t(total) else { return nil }
        self.file = file
        self.manifest = manifest
        self.offsets = offsets
    }

    public func page(_ position: Int) -> Data? {
        guard manifest.pages.indices.contains(position) else { return nil }
        let page = manifest.pages[position]
        var bytes = Data(count: page.length)
        var offset = 0
        let success = bytes.withUnsafeMutableBytes { pointer in
            while offset < pointer.count {
                let count = pread(file.fileDescriptor, pointer.baseAddress!.advanced(by: offset), min(32 * 1024, pointer.count - offset), off_t(offsets[position] + offset))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard success else { return nil }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        bytes.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &digest) }
        return Data(digest) == page.digest ? bytes : nil
    }
}
