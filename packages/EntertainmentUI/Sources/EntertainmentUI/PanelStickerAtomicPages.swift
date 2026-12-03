import CommonCrypto
import Darwin
import DocumentXPC
import Foundation

final class PanelStickerRecoveryGate {
    typealias Completion = (Result<[String], Error>) -> Void
    private var ready = false
    private var waiting: [Completion] = []

    func beginLoading() {
        ready = false
    }

    func request(_ completion: @escaping Completion, start: (@escaping Completion) -> Void) {
        if ready {
            start(completion)
        } else {
            waiting.append(completion)
        }
    }

    func finishLoading(start: (@escaping Completion) -> Void) {
        ready = true
        let requests = waiting
        waiting.removeAll()
        for request in requests { start(request) }
    }

    func cancel(_ deliver: (@escaping Completion) -> Void) {
        let requests = waiting
        waiting.removeAll()
        for request in requests { deliver(request) }
    }
}

final class PanelStickerAtomicPages {
    final class Snapshot {
        fileprivate let directory: Int32
        private let lease: Int32
        fileprivate let device: dev_t
        fileprivate let inode: ino_t
        let manifest: Data

        fileprivate init(directory: Int32, lease: Int32, device: dev_t, inode: ino_t, manifest: Data) {
            self.directory = directory
            self.lease = lease
            self.device = device
            self.inode = inode
            self.manifest = manifest
        }

        func openPage(_ position: Int) throws -> FileHandle {
            guard (0..<12000).contains(position) else { throw PanelStickerAtomicShardsError.invalid }
            let descriptor = openat(directory, String(format: "page-%05d", position), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }

        func identity() throws -> PanelStickerAtomicShards.Identity {
            let descriptor = dup(directory)
            guard descriptor >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            return PanelStickerAtomicShards.Identity(descriptor: descriptor, device: device, inode: inode)
        }

        deinit {
            flock(lease, LOCK_UN)
            close(lease)
            close(directory)
        }
    }

    private let root: URL

    enum Page {
        case data(Data)
        case reference(Snapshot, Int, DocumentStickerPageManifest.Page)
    }

    final class Prepared {
        let snapshot: Snapshot
        private let root: URL
        private let name: String
        private let expected: PanelStickerAtomicShards.Identity?
        private var finished = false

        fileprivate init(root: URL, name: String, expected: PanelStickerAtomicShards.Identity?, snapshot: Snapshot) {
            self.root = root
            self.name = name
            self.expected = expected
            self.snapshot = snapshot
        }

        func commit(retainPrevious: Bool = true, pin: DocumentStickerPageManifest? = nil, preservePrevious: (Snapshot, DocumentStickerPageManifest)? = nil, beforePublication: (() throws -> Void)? = nil, afterCurrentPublication: (() throws -> Void)? = nil) throws {
            guard !finished else { throw PanelStickerAtomicShardsError.invalid }
            let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard rootFD >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            defer { close(rootFD) }
            var info = stat()
            guard fstat(rootFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
            let lock = openat(rootFD, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard lock >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            defer { close(lock) }
            guard fstat(lock, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
                throw PanelStickerAtomicShardsError.io(errno)
            }
            defer { flock(lock, LOCK_UN) }
            let currentExists = fstatat(rootFD, "current", &info, AT_SYMLINK_NOFOLLOW) == 0
            if let expected {
                guard currentExists, (info.st_mode & S_IFMT) == S_IFDIR,
                      info.st_dev == expected.device, info.st_ino == expected.inode else { throw PanelStickerAtomicShardsError.conflict }
            } else {
                guard !currentExists && errno == ENOENT else { throw PanelStickerAtomicShardsError.conflict }
            }
            guard fstatat(rootFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR, info.st_dev == snapshot.device, info.st_ino == snapshot.inode else { throw PanelStickerAtomicShardsError.conflict }
            try beforePublication?()
            if let (previous, manifest) = preservePrevious, !manifest.pages.isEmpty {
                guard let expected, previous.device == expected.device, previous.inode == expected.inode,
                      manifest.isValid, DocumentStickerPageManifestWire.encode(manifest) == previous.manifest else { throw PanelStickerAtomicShardsError.invalid }
                let backups = try PanelStickerAtomicShards(root: root).recoveryNames().filter { $0.hasPrefix(".rebuild-") }
                guard backups.count < 64 else { throw PanelStickerAtomicShardsError.rebuildBackupLimit }
                let candidate = ".pending-" + UUID().uuidString
                guard mkdirat(rootFD, candidate, S_IRWXU) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                let backup = openat(rootFD, candidate, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard backup >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                defer { close(backup) }
                try PanelStickerAtomicPages.write(Data([1]), name: ".building", directory: backup)
                try PanelStickerAtomicPages.write(Data(), name: ".lease", directory: backup)
                for (position, page) in manifest.pages.enumerated() {
                    let source = try previous.openPage(position)
                    try PanelStickerAtomicPages.copy(source: source.fileDescriptor, page: page, name: String(format: "page-%05d", position), directory: backup)
                }
                try PanelStickerAtomicPages.write(previous.manifest, name: "manifest", directory: backup)
                guard fsync(backup) == 0, unlinkat(backup, ".building", 0) == 0, fsync(backup) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                var backupInfo = stat()
                let originalExists = fstatat(rootFD, "rebuild-backup", &backupInfo, AT_SYMLINK_NOFOLLOW) == 0
                guard originalExists || errno == ENOENT else { throw PanelStickerAtomicShardsError.io(errno) }
                let backupTarget = originalExists ? ".rebuild-" + UUID().uuidString : "rebuild-backup"
                guard renameatx_np(rootFD, candidate, rootFD, backupTarget, UInt32(RENAME_EXCL)) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                guard fsync(rootFD) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            }
            var backupName: String?
            if let pin {
                guard pin.isValid, DocumentStickerPageManifestWire.encode(pin) == snapshot.manifest else { throw PanelStickerAtomicShardsError.invalid }
                let candidate = ".pending-" + UUID().uuidString
                guard mkdirat(rootFD, candidate, S_IRWXU) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                let backup = openat(rootFD, candidate, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard backup >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                defer { close(backup) }
                try PanelStickerAtomicPages.write(Data([1]), name: ".building", directory: backup)
                try PanelStickerAtomicPages.write(Data(), name: ".lease", directory: backup)
                for (position, page) in pin.pages.enumerated() {
                    let source = try snapshot.openPage(position)
                    try PanelStickerAtomicPages.copy(source: source.fileDescriptor, page: page, name: String(format: "page-%05d", position), directory: backup)
                }
                try PanelStickerAtomicPages.write(snapshot.manifest, name: "manifest", directory: backup)
                guard fsync(backup) == 0, unlinkat(backup, ".building", 0) == 0, fsync(backup) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                backupName = candidate
            }
            guard unlinkat(snapshot.directory, ".building", 0) == 0, fsync(snapshot.directory) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            guard renameatx_np(rootFD, name, rootFD, "current", UInt32(currentExists ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
                if errno == ENOTSUP || errno == EINVAL { throw PanelStickerAtomicShardsError.unsupportedFilesystem }
                throw PanelStickerAtomicShardsError.io(errno)
            }
            finished = true
            do { try afterCurrentPublication?() } catch { throw PanelStickerAtomicShardsError.publishedButSyncFailed(EIO) }
            var hadOldBackup = false
            if let backupName {
                var backupInfo = stat()
                hadOldBackup = fstatat(rootFD, "import-backup", &backupInfo, AT_SYMLINK_NOFOLLOW) == 0
                guard hadOldBackup || errno == ENOENT else { throw PanelStickerAtomicShardsError.publishedButSyncFailed(errno) }
                if hadOldBackup && ((backupInfo.st_mode & S_IFMT) != S_IFDIR || backupInfo.st_uid != geteuid() || backupInfo.st_mode & 0o077 != 0) { throw PanelStickerAtomicShardsError.publishedButSyncFailed(EINVAL) }
                guard renameatx_np(rootFD, backupName, rootFD, "import-backup", UInt32(hadOldBackup ? RENAME_SWAP : RENAME_EXCL)) == 0 else { throw PanelStickerAtomicShardsError.publishedButSyncFailed(errno) }
            }
            guard fsync(rootFD) == 0 else { throw PanelStickerAtomicShardsError.publishedButSyncFailed(errno) }
            if hadOldBackup, let backupName {
                let oldBackup = openat(rootFD, backupName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if oldBackup >= 0 {
                    try? PanelStickerAtomicPages.write(Data([1]), name: ".reclaimable", directory: oldBackup)
                    _ = fsync(oldBackup)
                    close(oldBackup)
                }
            }
            if currentExists && !retainPrevious {
                let old = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if old >= 0 {
                    try? PanelStickerAtomicPages.write(Data([1]), name: ".reclaimable", directory: old)
                    _ = fsync(old)
                    close(old)
                }
            }
        }
    }

    init(root: URL) { self.root = root }

    func open() throws -> Snapshot { try open(name: "current") }

    func openRecovery(name: String) throws -> Snapshot {
        guard name == "import-backup" || name == "rebuild-backup" || name == "rebuild-recent" || ((name.hasPrefix(".pending-") || name.hasPrefix(".rebuild-")) && UUID(uuidString: String(name.dropFirst(9))) != nil) else { throw PanelStickerAtomicShardsError.invalid }
        return try open(name: name)
    }

    private func open(name: String) throws -> Snapshot {
        let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR,
              rootInfo.st_uid == geteuid(), rootInfo.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
        let lock = openat(rootFD, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard lock >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(lock) }
        var info = stat()
        guard fstat(lock, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
        guard flock(lock, LOCK_SH | LOCK_NB) == 0 else { throw PanelStickerAtomicShardsError.busy }
        defer { flock(lock, LOCK_UN) }
        let directory = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        do {
            guard fstat(directory, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
            if name != "current" {
                var marker = stat()
                if fstatat(directory, ".building", &marker, AT_SYMLINK_NOFOLLOW) == 0 || fstatat(directory, ".reclaimable", &marker, AT_SYMLINK_NOFOLLOW) == 0 { throw PanelStickerAtomicShardsError.invalid }
            }
            let device = info.st_dev
            let inode = info.st_ino
            let lease = openat(directory, ".lease", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard lease >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            do {
                guard fstat(lease, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                      info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
                guard flock(lease, LOCK_SH | LOCK_NB) == 0 else { throw PanelStickerAtomicShardsError.busy }
                let manifestFD = openat(directory, "manifest", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard manifestFD >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                defer { close(manifestFD) }
                guard fstat(manifestFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                      info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                      info.st_size >= 12, info.st_size <= 12 + 12000 * 36 else { throw PanelStickerAtomicShardsError.invalid }
                var manifest = Data(count: Int(info.st_size))
                var offset = 0
                try manifest.withUnsafeMutableBytes { bytes in
                    while offset < bytes.count {
                        let count = Darwin.read(manifestFD, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                        offset += count
                    }
                }
                return Snapshot(directory: directory, lease: lease, device: device, inode: inode, manifest: manifest)
            } catch {
                flock(lease, LOCK_UN)
                close(lease)
                throw error
            }
        } catch {
            close(directory)
            throw error
        }
    }

    func publish(expected: PanelStickerAtomicShards.Identity?, retainPrevious: Bool = true, beforePublication: (() throws -> Void)? = nil, produce: (_ emit: (Page) throws -> Void) throws -> Void) throws {
        let prepared = try prepare(expected: expected, produce: produce)
        try prepared.commit(retainPrevious: retainPrevious, beforePublication: beforePublication)
    }

    func prepareEmpty(expected: PanelStickerAtomicShards.Identity?) throws -> Prepared {
        try prepare(expected: expected) { _ in }
    }

    func prepare(expected: PanelStickerAtomicShards.Identity?, produce: (_ emit: (Page) throws -> Void) throws -> Void) throws -> Prepared {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR,
              rootInfo.st_uid == geteuid(), rootInfo.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
        let lock = openat(rootFD, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(lock) }
        var lockInfo = stat()
        guard fstat(lock, &lockInfo) == 0, (lockInfo.st_mode & S_IFMT) == S_IFREG,
              lockInfo.st_uid == geteuid(), lockInfo.st_mode & 0o077 == 0 else { throw PanelStickerAtomicShardsError.invalid }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { flock(lock, LOCK_UN) }
        try PanelStickerAtomicShards.cleanAbandoned(rootFD)
        var current = stat()
        let currentExists = fstatat(rootFD, "current", &current, AT_SYMLINK_NOFOLLOW) == 0
        if let expected {
            guard currentExists, (current.st_mode & S_IFMT) == S_IFDIR,
                  current.st_dev == expected.device, current.st_ino == expected.inode else { throw PanelStickerAtomicShardsError.conflict }
        } else {
            guard !currentExists && errno == ENOENT else { throw PanelStickerAtomicShardsError.conflict }
        }
        let name = ".pending-" + UUID().uuidString
        guard mkdirat(rootFD, name, S_IRWXU) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        let stage = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stage >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(stage) }
        try Self.write(Data([1]), name: ".building", directory: stage)
        try Self.write(Data(), name: ".lease", directory: stage)
        var entries: [DocumentStickerPageManifest.Page] = []
        var total = 0
        try produce { page in
            let descriptor: DocumentStickerPageManifest.Page
            let target = String(format: "page-%05d", entries.count)
            switch page {
            case let .data(bytes):
                var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
                bytes.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &digest) }
                descriptor = .init(length: bytes.count, digest: Data(digest))
                guard entries.count < 12000, (5...DocumentStickerPageLimits.maximumBytes).contains(bytes.count),
                      bytes.count <= 256 * 1024 * 1024 - total else { throw PanelStickerAtomicShardsError.tooLarge }
                try Self.write(bytes, name: target, directory: stage)
            case let .reference(snapshot, position, existing):
                descriptor = existing
                guard let expected, snapshot.device == expected.device, snapshot.inode == expected.inode,
                      entries.count < 12000, (0..<12000).contains(position),
                      (5...DocumentStickerPageLimits.maximumBytes).contains(existing.length), existing.digest.count == 32,
                      existing.length <= 256 * 1024 * 1024 - total else { throw PanelStickerAtomicShardsError.tooLarge }
                let source = String(format: "page-%05d", position)
                var info = stat()
                guard fstatat(snapshot.directory, source, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                      info.st_size == off_t(existing.length) else { throw PanelStickerAtomicShardsError.invalid }
                guard linkat(snapshot.directory, source, stage, target, 0) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            }
            total += descriptor.length
            entries.append(descriptor)
        }
        guard let manifest = DocumentStickerPageManifestWire.encode(.init(pages: entries)) else { throw PanelStickerAtomicShardsError.invalid }
        try Self.write(manifest, name: "manifest", directory: stage)
        guard fsync(stage) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        let lease = openat(stage, ".lease", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard lease >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        guard flock(lease, LOCK_SH | LOCK_NB) == 0 else { let error = errno; close(lease); throw PanelStickerAtomicShardsError.io(error) }
        let directory = dup(stage)
        guard directory >= 0 else { let error = errno; flock(lease, LOCK_UN); close(lease); throw PanelStickerAtomicShardsError.io(error) }
        var stageInfo = stat()
        guard fstat(directory, &stageInfo) == 0 else { let error = errno; close(directory); flock(lease, LOCK_UN); close(lease); throw PanelStickerAtomicShardsError.io(error) }
        let snapshot = Snapshot(directory: directory, lease: lease, device: stageInfo.st_dev, inode: stageInfo.st_ino, manifest: manifest)
        return Prepared(root: root, name: name, expected: expected, snapshot: snapshot)
    }

    private static func write(_ bytes: Data, name: String, directory: Int32) throws {
        let file = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard file >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(file) }
        var offset = 0
        try bytes.withUnsafeBytes { pointer in
            while offset < bytes.count {
                let count = Darwin.write(file, pointer.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
    }

    private static func copy(source: Int32, page: DocumentStickerPageManifest.Page, name: String, directory: Int32) throws {
        var info = stat()
        guard fstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0, info.st_size == off_t(page.length) else { throw PanelStickerAtomicShardsError.invalid }
        let destination = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard destination >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(destination) }
        var hash = CC_SHA256_CTX()
        CC_SHA256_Init(&hash)
        var offset = 0
        while offset < page.length {
            let count = min(1024 * 1024, page.length - offset)
            var buffer = Data(count: count)
            let received = buffer.withUnsafeMutableBytes { pread(source, $0.baseAddress, count, off_t(offset)) }
            if received < 0 && errno == EINTR { continue }
            guard received > 0 else { throw PanelStickerAtomicShardsError.io(EIO) }
            buffer.count = received
            buffer.withUnsafeBytes { _ = CC_SHA256_Update(&hash, $0.baseAddress, CC_LONG($0.count)) }
            var written = 0
            try buffer.withUnsafeBytes { bytes in
                while written < received {
                    let count = Darwin.write(destination, bytes.baseAddress!.advanced(by: written), received - written)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw PanelStickerAtomicShardsError.io(EIO) }
                    written += count
                }
            }
            offset += received
        }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &hash)
        guard Data(digest) == page.digest else { throw PanelStickerAtomicShardsError.invalid }
        guard fsync(destination) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
    }
}
