import CommonCrypto
import Darwin
import Foundation

enum ArchiveAllPeersStorageError: Error {
    case system(Int32)
    case invalidData
    case conflict
    case outcomeUncertain
    case invalidScope
}

final class ArchiveAllPeersFileStorage: ArchiveAllPeersStorage {
    enum WriteStage { case beforeRename, afterRename }
    private let basePath: URL
    private let scope: ArchiveAllPeersScope
    private let name: String
    private let fault: (WriteStage) throws -> Void
    private static let limit = 128 * 1024

    init(basePath: URL, scope: ArchiveAllPeersScope, fault: @escaping (WriteStage) throws -> Void = { _ in }) throws {
        guard basePath.isFileURL, scope.isValid else { throw ArchiveAllPeersStorageError.invalidScope }
        self.basePath = basePath
        self.scope = scope
        self.fault = fault
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(scope)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        encoded.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &digest) }
        self.name = digest.map { String(format: "%02x", $0) }.joined()
    }

    private func systemError() -> ArchiveAllPeersStorageError { .system(errno) }

    private func withLockedDirectory<T>(_ body: (Int32) throws -> T) throws -> T {
        let base = open(basePath.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard base >= 0 else { throw systemError() }
        defer { close(base) }
        let created = mkdirat(base, "archive-all-peers", 0o700) == 0
        if !created && errno != EEXIST { throw systemError() }
        if created && fsync(base) != 0 { throw systemError() }
        let directory = openat(base, "archive-all-peers", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else { throw systemError() }
        defer { close(directory) }
        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0, directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o077 == 0 else {
            throw ArchiveAllPeersStorageError.invalidData
        }
        let lock = openat(directory, name + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw systemError() }
        defer { close(lock) }
        var info = stat()
        guard fstat(lock, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw ArchiveAllPeersStorageError.invalidData }
        while flock(lock, LOCK_EX) != 0 {
            if errno != EINTR { throw systemError() }
        }
        defer { flock(lock, LOCK_UN) }
        return try body(directory)
    }

    private func read(_ directory: Int32) throws -> ArchiveAllPeersCheckpoint? {
        let descriptor = openat(directory, name + ".json", O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw systemError()
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_size > 0, info.st_size <= Self.limit else { throw ArchiveAllPeersStorageError.invalidData }
        var data = Data(count: Int(info.st_size))
        let filled = try data.withUnsafeMutableBytes { buffer -> Int in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ArchiveAllPeersStorageError.invalidData }
                offset += count
            }
            return offset
        }
        guard filled == data.count, let checkpoint = try? JSONDecoder().decode(ArchiveAllPeersCheckpoint.self, from: data),
              checkpoint.scope == scope, checkpoint.isValid else { throw ArchiveAllPeersStorageError.invalidData }
        return checkpoint
    }

    func load() throws -> ArchiveAllPeersCheckpoint? {
        try withLockedDirectory { try read($0) }
    }

    func compareAndSave(expected: ArchiveAllPeersCheckpoint?, next: ArchiveAllPeersCheckpoint) throws {
        guard next.scope == scope, next.isValid, expected.map({ $0.scope == scope && $0.isValid }) ?? true else { throw ArchiveAllPeersStorageError.invalidScope }
        let data = try JSONEncoder().encode(next)
        guard data.count <= Self.limit else { throw ArchiveAllPeersStorageError.invalidData }
        try withLockedDirectory { directory in
            guard try read(directory) == expected else { throw ArchiveAllPeersStorageError.conflict }
            let temporary = "." + name + "." + UUID().uuidString + ".tmp"
            let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw systemError() }
            defer { close(descriptor); unlinkat(directory, temporary, 0) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw systemError() }
                    offset += count
                }
            }
            guard fsync(descriptor) == 0 else { throw systemError() }
            try fault(.beforeRename)
            guard renameat(directory, temporary, directory, name + ".json") == 0 else { throw systemError() }
            do {
                try fault(.afterRename)
                guard fsync(directory) == 0 else { throw systemError() }
            } catch {
                throw ArchiveAllPeersStorageError.outcomeUncertain
            }
        }
    }
}
