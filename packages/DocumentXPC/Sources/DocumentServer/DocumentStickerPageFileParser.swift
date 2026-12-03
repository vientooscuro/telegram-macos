import Darwin
import DocumentXPC
import Foundation

enum DocumentStickerPageFileParser {
    static func parse(descriptor: Int32, length: Int, digest: Data, cancelled: () -> Bool) -> DocumentStickerIndex? {
        var info = stat()
        guard fcntl(descriptor, F_GETFL) & O_ACCMODE == O_RDONLY,
              fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), (info.st_mode & 0o077) == 0,
              info.st_size == off_t(length),
              let accumulator = DocumentStickerStreamAccumulator(length: length, digest: digest) else { return nil }
        var offset = 0
        while offset < length {
            guard !cancelled() else { accumulator.cancel(); return nil }
            let count = min(DocumentStickerStreamAccumulator.maximumChunkBytes, length - offset)
            var chunk = Data(count: count)
            let received = chunk.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, off_t(offset)) }
            if received < 0 && errno == EINTR { continue }
            guard received > 0 else { accumulator.cancel(); return nil }
            chunk.count = received
            guard accumulator.append(chunk) else { return nil }
            offset += received
        }
        guard !cancelled(), fstat(descriptor, &info) == 0, info.st_size == off_t(length) else { accumulator.cancel(); return nil }
        return accumulator.finish()
    }
}
