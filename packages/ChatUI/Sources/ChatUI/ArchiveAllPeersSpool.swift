import Darwin
import Foundation

final class ArchiveAllPeersSpool {
    private let storage: ArchiveAllPeersFileStorage
    init(storage: ArchiveAllPeersFileStorage) { self.storage = storage }

    private func directories<T>(_ body: (Int32, Int32) throws -> T) throws -> T {
        try storage.withLockedDirectory { parent in
            func directory(_ suffix: String) throws -> Int32 {
                let name = storage.name + suffix
                let created = mkdirat(parent, name, 0o700) == 0
                if !created && errno != EEXIST { throw ArchiveAllPeersStorageError.system(errno) }
                if created && fsync(parent) != 0 { throw ArchiveAllPeersStorageError.system(errno) }
                let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { throw ArchiveAllPeersStorageError.system(errno) }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
                    close(fd); throw ArchiveAllPeersStorageError.invalidData
                }
                return fd
            }
            let ready = try directory(".ready")
            defer { close(ready) }
            let delayed = try directory(".delayed")
            defer { close(delayed) }
            return try body(ready, delayed)
        }
    }

    private func name(_ peer: Int64) -> String { String(format: "%016llx", UInt64(bitPattern: peer)) }

    private func exists(_ name: String, in directory: Int32) throws -> Bool {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw ArchiveAllPeersStorageError.system(errno)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size == 0 else {
            throw ArchiveAllPeersStorageError.invalidData
        }
        return true
    }

    private func names(_ directory: Int32, limit: Int = 100) throws -> [String] {
        let descriptor = dup(directory)
        guard descriptor >= 0, let stream = fdopendir(descriptor) else {
            if descriptor >= 0 { close(descriptor) }
            throw ArchiveAllPeersStorageError.system(errno)
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var result: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            guard try exists(name, in: directory) else { throw ArchiveAllPeersStorageError.invalidData }
            result.append(name)
            if result.count == limit { break }
            errno = 0
        }
        if result.count < limit && errno != 0 { throw ArchiveAllPeersStorageError.system(errno) }
        return result
    }

    func enqueue(_ peers: [Int64]) throws {
        guard peers.count <= 100, Set(peers).count == peers.count, peers.allSatisfy({ $0 != 0 && $0 != Int64.min }) else { throw ArchiveAllPeersStorageError.invalidData }
        try directories { ready, delayed in
            for peer in peers {
                let name = name(peer)
                if try exists(name, in: ready) || exists(name, in: delayed) { continue }
                let fd = openat(ready, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw ArchiveAllPeersStorageError.system(errno) }
                let result = fsync(fd)
                let code = errno
                close(fd)
                guard result == 0 else { throw ArchiveAllPeersStorageError.system(code) }
            }
            guard fsync(ready) == 0 else { throw ArchiveAllPeersStorageError.system(errno) }
        }
    }

    func readyNames(limit: Int = 100) throws -> [String] { try directories { ready, _ in try names(ready, limit: limit) } }
    func hasDelayed() throws -> Bool { try directories { _, delayed in try !names(delayed, limit: 1).isEmpty } }

    private func move(_ name: String, from source: Int32, to destination: Int32) throws {
        guard try exists(name, in: source) else { return }
        if try !exists(name, in: destination) {
            let fd = openat(destination, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw ArchiveAllPeersStorageError.system(errno) }
            let result = fsync(fd)
            let code = errno
            close(fd)
            guard result == 0 else { throw ArchiveAllPeersStorageError.system(code) }
        }
        guard fsync(destination) == 0 else { throw ArchiveAllPeersStorageError.system(errno) }
        guard unlinkat(source, name, 0) == 0 else { throw ArchiveAllPeersStorageError.system(errno) }
        guard fsync(source) == 0 else { throw ArchiveAllPeersStorageError.outcomeUncertain }
    }

    func deferPeer(_ peer: Int64) throws {
        try directories { ready, delayed in try move(name(peer), from: ready, to: delayed) }
    }

    func remove(_ peer: Int64) throws {
        try directories { ready, _ in
            let name = name(peer)
            guard try exists(name, in: ready) else { return }
            guard unlinkat(ready, name, 0) == 0 else { throw ArchiveAllPeersStorageError.system(errno) }
            guard fsync(ready) == 0 else { throw ArchiveAllPeersStorageError.outcomeUncertain }
        }
    }

    func rearm() throws -> Bool {
        try directories { ready, delayed in
            guard let name = try names(delayed, limit: 1).first else { return false }
            try move(name, from: delayed, to: ready)
            return true
        }
    }
}
