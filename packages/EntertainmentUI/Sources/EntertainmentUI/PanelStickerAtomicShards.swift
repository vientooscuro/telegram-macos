import CommonCrypto
import Darwin
import Foundation

enum PanelStickerAtomicShardsError: Error {
    case unavailable
    case busy
    case conflict
    case invalid
    case tooLarge
    case unsupportedFilesystem
    case recoveryRequired
    case rebuildBackupLimit
    case io(Int32)
    case publishedButSyncFailed(Int32)
}

final class PanelStickerAtomicShards {
    static let shardCount = 64
    static let manifestBytes = 8 + shardCount * 36
    static let maximumBytes = 64 * 1024 * 1024 - manifestBytes
    static let maximumShardBytes = 4 * 1024 * 1024

    final class Identity {
        fileprivate let descriptor: Int32
        let device: dev_t
        let inode: ino_t

        init(descriptor: Int32, device: dev_t, inode: ino_t) {
            self.descriptor = descriptor
            self.device = device
            self.inode = inode
        }

        deinit { close(descriptor) }
    }

    final class Snapshot {
        fileprivate let descriptor: Int32
        fileprivate let lease: Int32
        fileprivate let device: dev_t
        fileprivate let inode: ino_t
        let sizes: [Int]
        let manifest: Data
        fileprivate let digests: [Data]

        fileprivate init(descriptor: Int32, lease: Int32, device: dev_t, inode: ino_t, sizes: [Int], manifest: Data, digests: [Data]) {
            self.descriptor = descriptor
            self.lease = lease
            self.device = device
            self.inode = inode
            self.sizes = sizes
            self.manifest = manifest
            self.digests = digests
        }

        func readShard(_ index: Int) throws -> Data? {
            guard (0..<PanelStickerAtomicShards.shardCount).contains(index) else { throw PanelStickerAtomicShardsError.invalid }
            return try PanelStickerAtomicShards.read(index: index, directory: descriptor, remaining: PanelStickerAtomicShards.maximumShardBytes)
        }

        func identity() throws -> Identity {
            let duplicate = dup(descriptor)
            guard duplicate >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            return Identity(descriptor: duplicate, device: device, inode: inode)
        }

        deinit {
            flock(lease, LOCK_UN)
            close(lease)
            close(descriptor)
        }
    }

    private let root: URL

    init(root: URL) { self.root = root }

    func open() throws -> Snapshot? {
        let rootDescriptor: Int32
        do {
            rootDescriptor = try openRoot(create: false)
        } catch PanelStickerAtomicShardsError.unavailable {
            return nil
        }
        defer { close(rootDescriptor) }
        let lock = openat(rootDescriptor, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if lock < 0 {
            if errno == ENOENT {
                var current = stat()
                if fstatat(rootDescriptor, "current", &current, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT { return nil }
            }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { close(lock) }
        try Self.validateLock(lock)
        guard flock(lock, LOCK_SH | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { flock(lock, LOCK_UN) }
        return try openCurrent(rootDescriptor)
    }

    private func openCurrent(_ rootDescriptor: Int32) throws -> Snapshot? {
        try openGeneration(rootDescriptor, name: "current")
    }

    private func openGeneration(_ rootDescriptor: Int32, name: String) throws -> Snapshot? {
        let descriptor = openat(rootDescriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        do {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            try Self.validateDirectory(info)
            let lease = try Self.openLease(directory: descriptor, exclusive: false)
            var sizes: [Int] = []
            var digests: [Data] = []
            var total = 0
            do {
                for index in 0..<Self.shardCount {
                    let value = try Self.read(index: index, directory: descriptor, remaining: min(Self.maximumShardBytes, Self.maximumBytes - total))
                    total += value?.count ?? 0
                    sizes.append(value?.count ?? 0)
                    digests.append(Self.digest(value ?? Data()))
                }
                guard let manifest = try Self.readFile(name: "manifest", directory: descriptor, remaining: Self.manifestBytes, allowEmpty: false), manifest.count == Self.manifestBytes else { throw PanelStickerAtomicShardsError.invalid }
                return Snapshot(descriptor: descriptor, lease: lease, device: info.st_dev, inode: info.st_ino, sizes: sizes, manifest: manifest, digests: digests)
            } catch {
                flock(lease, LOCK_UN)
                close(lease)
                throw error
            }
        } catch {
            close(descriptor)
            throw error
        }
    }

    func publish(changes: [Int: Data], expected: Snapshot?, replacingCorrupt: Identity? = nil, restoring source: Snapshot? = nil, beforePublication: (() throws -> Void)? = nil, afterPublicationBeforeSync: (() throws -> Void)? = nil) throws -> Snapshot {
        guard expected == nil || replacingCorrupt == nil else { throw PanelStickerAtomicShardsError.invalid }
        if source != nil && (!changes.isEmpty || expected != nil) { throw PanelStickerAtomicShardsError.invalid }
        if replacingCorrupt != nil && source == nil && changes.count != Self.shardCount { throw PanelStickerAtomicShardsError.invalid }
        guard changes.keys.allSatisfy({ (0..<Self.shardCount).contains($0) }),
              changes.values.allSatisfy({ $0.count <= Self.maximumShardBytes }) else { throw PanelStickerAtomicShardsError.tooLarge }
        let rootDescriptor = try openRoot(create: true)
        defer { close(rootDescriptor) }
        let lock = openat(rootDescriptor, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(lock) }
        try Self.validateLock(lock)
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { flock(lock, LOCK_UN) }
        if source == nil { try Self.cleanAbandoned(rootDescriptor) }
        var currentInfo = stat()
        let currentExists = fstatat(rootDescriptor, "current", &currentInfo, AT_SYMLINK_NOFOLLOW) == 0
        if !currentExists && errno != ENOENT { throw PanelStickerAtomicShardsError.io(errno) }
        if let expected {
            guard currentExists, (currentInfo.st_mode & S_IFMT) == S_IFDIR,
                  currentInfo.st_dev == expected.device, currentInfo.st_ino == expected.inode else { throw PanelStickerAtomicShardsError.conflict }
        } else if let replacingCorrupt {
            guard currentExists, (currentInfo.st_mode & S_IFMT) == S_IFDIR,
                  currentInfo.st_dev == replacingCorrupt.device, currentInfo.st_ino == replacingCorrupt.inode else { throw PanelStickerAtomicShardsError.conflict }
        } else if currentExists {
            throw PanelStickerAtomicShardsError.conflict
        }
        var size = 0
        let base = source ?? expected
        for index in 0..<Self.shardCount {
            size += changes[index]?.count ?? base?.sizes[index] ?? 0
            guard size <= Self.maximumBytes else { throw PanelStickerAtomicShardsError.tooLarge }
        }
        let staging = ".pending-" + UUID().uuidString
        guard mkdirat(rootDescriptor, staging, S_IRWXU) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        let stagingDescriptor = openat(rootDescriptor, staging, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stagingDescriptor >= 0 else {
            _ = unlinkat(rootDescriptor, staging, AT_REMOVEDIR)
            throw PanelStickerAtomicShardsError.io(errno)
        }
        var preserveStaging = false
        var didPublish = false
        defer {
            close(stagingDescriptor)
            if !preserveStaging {
                if didPublish && currentExists { Self.reclaim(directory: rootDescriptor, name: staging) }
                else { Self.removeKnownFiles(directory: rootDescriptor, name: staging) }
            }
        }
        try Self.write(Data([1]), name: ".building", directory: stagingDescriptor)
        try Self.write(Data(), name: ".lease", directory: stagingDescriptor)
        var manifest = Data("TSHARD1\0".utf8)
        var nextSizes: [Int] = []
        var nextDigests: [Data] = []
        for index in 0..<Self.shardCount {
            let name = Self.name(index)
            let changed = changes[index]
            let lengthValue = changed?.count ?? base?.sizes[index] ?? 0
            var length = UInt32(lengthValue).littleEndian
            withUnsafeBytes(of: &length) { manifest.append(contentsOf: $0) }
            let digest = changed.map(Self.digest) ?? base?.digests[index] ?? Self.digest(Data())
            manifest.append(digest)
            nextSizes.append(lengthValue)
            nextDigests.append(digest)
            if let data = changes[index] {
                try Self.write(data, name: name, directory: stagingDescriptor)
            } else if let base {
                guard linkat(base.descriptor, name, stagingDescriptor, name, 0) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
            } else {
                try Self.write(Data(), name: name, directory: stagingDescriptor)
            }
        }
        try Self.write(manifest, name: "manifest", directory: stagingDescriptor)
        guard fsync(stagingDescriptor) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        guard unlinkat(stagingDescriptor, ".building", 0) == 0, fsync(stagingDescriptor) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        try beforePublication?()
        if currentExists {
            guard renameatx_np(rootDescriptor, staging, rootDescriptor, "current", UInt32(RENAME_SWAP)) == 0 else {
                if errno == ENOTSUP || errno == EINVAL { throw PanelStickerAtomicShardsError.unsupportedFilesystem }
                throw PanelStickerAtomicShardsError.io(errno)
            }
        } else {
            guard renameatx_np(rootDescriptor, staging, rootDescriptor, "current", UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw PanelStickerAtomicShardsError.conflict }
                throw PanelStickerAtomicShardsError.io(errno)
            }
        }
        didPublish = true
        preserveStaging = true
        do {
            try afterPublicationBeforeSync?()
        } catch {
            throw PanelStickerAtomicShardsError.publishedButSyncFailed(EIO)
        }
        if fsync(rootDescriptor) != 0 { throw PanelStickerAtomicShardsError.publishedButSyncFailed(errno) }
        let descriptor = openat(rootDescriptor, "current", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw PanelStickerAtomicShardsError.publishedButSyncFailed(errno) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let error = errno
            close(descriptor)
            throw PanelStickerAtomicShardsError.publishedButSyncFailed(error)
        }
        let lease: Int32
        do { lease = try Self.openLease(directory: descriptor, exclusive: false) }
        catch { close(descriptor); throw PanelStickerAtomicShardsError.publishedButSyncFailed(EIO) }
        let result = Snapshot(descriptor: descriptor, lease: lease, device: info.st_dev, inode: info.st_ino, sizes: nextSizes, manifest: manifest, digests: nextDigests)
        if currentExists && replacingCorrupt == nil {
            let oldDirectory = openat(rootDescriptor, staging, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if oldDirectory >= 0 {
                try? Self.write(Data([1]), name: ".reclaimable", directory: oldDirectory)
                _ = fsync(oldDirectory)
                close(oldDirectory)
            }
        }
        preserveStaging = replacingCorrupt != nil
        return result
    }

    func currentIdentity() throws -> Identity? {
        let rootDescriptor: Int32
        do { rootDescriptor = try openRoot(create: false) }
        catch PanelStickerAtomicShardsError.unavailable { return nil }
        defer { close(rootDescriptor) }
        let lock = openat(rootDescriptor, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard lock >= 0 else {
            if errno == ENOENT {
                var current = stat()
                if fstatat(rootDescriptor, "current", &current, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT { return nil }
            }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { close(lock) }
        try Self.validateLock(lock)
        guard flock(lock, LOCK_SH | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { flock(lock, LOCK_UN) }
        let descriptor = openat(rootDescriptor, "current", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { let error = errno; close(descriptor); throw PanelStickerAtomicShardsError.io(error) }
        do { try Self.validateDirectory(info) } catch { close(descriptor); throw error }
        return Identity(descriptor: descriptor, device: info.st_dev, inode: info.st_ino)
    }

    func hasChanged(since snapshot: Snapshot?) throws -> Bool {
        let identity = try currentIdentity()
        switch (snapshot, identity) {
        case (nil, nil): return false
        case let (snapshot?, identity?): return snapshot.device != identity.device || snapshot.inode != identity.inode
        default: return true
        }
    }

    func hasChanged(sinceIdentity previous: Identity?) throws -> Bool {
        let current = try currentIdentity()
        switch (previous, current) {
        case (nil, nil): return false
        case let (previous?, current?): return previous.device != current.device || previous.inode != current.inode
        default: return true
        }
    }

    func recoveryNames() throws -> [String] {
        let rootDescriptor = try openRoot(create: false)
        defer { close(rootDescriptor) }
        let duplicate = dup(rootDescriptor)
        guard duplicate >= 0, let directory = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { closedir(directory) }
        var names: [String] = []
        var scanned = 0
        while let entry = readdir(directory) {
            scanned += 1
            guard scanned <= 1024 else { throw PanelStickerAtomicShardsError.recoveryRequired }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard (name.hasPrefix(".pending-") || name.hasPrefix(".rebuild-")), UUID(uuidString: String(name.dropFirst(9))) != nil else { continue }
            let candidate = openat(rootDescriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard candidate >= 0 else { continue }
            var info = stat()
            let valid = fstat(candidate, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
            var marker = stat()
            let building = fstatat(candidate, ".building", &marker, AT_SYMLINK_NOFOLLOW) == 0
            let reclaimable = fstatat(candidate, ".reclaimable", &marker, AT_SYMLINK_NOFOLLOW) == 0
            close(candidate)
            if valid && !building && !reclaimable { names.append(name) }
        }
        return names.sorted()
    }

    func deleteRebuildRecovery(name: String, afterMark: (() throws -> Void)? = nil, afterRename: (() throws -> Void)? = nil) throws {
        guard name.hasPrefix(".rebuild-"), UUID(uuidString: String(name.dropFirst(9))) != nil else { throw PanelStickerAtomicShardsError.invalid }
        let rootDescriptor = try openRoot(create: false)
        defer { close(rootDescriptor) }
        let lock = openat(rootDescriptor, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard lock >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(lock) }
        try Self.validateLock(lock)
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { flock(lock, LOCK_UN) }
        let descriptor = openat(rootDescriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        try Self.validateDirectory(info)
        let lease = try Self.openLease(directory: descriptor, exclusive: true)
        defer { flock(lease, LOCK_UN); close(lease) }
        let marker = openat(descriptor, ".reclaimable", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard marker >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        let synced = fsync(marker) == 0
        let markerError = errno
        close(marker)
        guard synced else { throw PanelStickerAtomicShardsError.io(markerError) }
        guard fsync(descriptor) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        try afterMark?()
        let deleting = ".deleting-" + UUID().uuidString
        guard renameatx_np(rootDescriptor, name, rootDescriptor, deleting, UInt32(RENAME_EXCL)) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        guard fsync(rootDescriptor) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        try afterRename?()
        Self.removeKnownFiles(directory: rootDescriptor, name: deleting)
        guard fstatat(rootDescriptor, deleting, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw PanelStickerAtomicShardsError.io(EIO) }
        guard fsync(rootDescriptor) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
    }

    func openRecovery(name: String) throws -> Snapshot {
        guard name.hasPrefix(".pending-"), UUID(uuidString: String(name.dropFirst(9))) != nil else { throw PanelStickerAtomicShardsError.invalid }
        let rootDescriptor = try openRoot(create: false)
        defer { close(rootDescriptor) }
        let lock = openat(rootDescriptor, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard lock >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(lock) }
        try Self.validateLock(lock)
        guard flock(lock, LOCK_SH | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { flock(lock, LOCK_UN) }
        guard let snapshot = try openGeneration(rootDescriptor, name: name) else { throw PanelStickerAtomicShardsError.unavailable }
        var marker = stat()
        if fstatat(snapshot.descriptor, ".building", &marker, AT_SYMLINK_NOFOLLOW) == 0 || fstatat(snapshot.descriptor, ".reclaimable", &marker, AT_SYMLINK_NOFOLLOW) == 0 { throw PanelStickerAtomicShardsError.invalid }
        return snapshot
    }

    private static func validateLock(_ descriptor: Int32) throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0 else { throw PanelStickerAtomicShardsError.invalid }
    }

    private static func validateDirectory(_ info: stat) throws {
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0 else { throw PanelStickerAtomicShardsError.invalid }
    }

    private static func openLease(directory: Int32, exclusive: Bool) throws -> Int32 {
        let lease = openat(directory, ".lease", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard lease >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        do {
            try validateLock(lease)
            guard flock(lease, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
                if errno == EWOULDBLOCK { throw PanelStickerAtomicShardsError.busy }
                throw PanelStickerAtomicShardsError.io(errno)
            }
            return lease
        } catch { close(lease); throw error }
    }

    private func openRoot(create: Bool) throws -> Int32 {
        if create { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        let descriptor = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw PanelStickerAtomicShardsError.unavailable }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { let error = errno; close(descriptor); throw PanelStickerAtomicShardsError.io(error) }
        do { try Self.validateDirectory(info) } catch { close(descriptor); throw error }
        return descriptor
    }

    private static func name(_ index: Int) -> String { String(format: "%02x", index) }

    private static func read(index: Int, directory: Int32, remaining: Int) throws -> Data? {
        try readFile(name: name(index), directory: directory, remaining: remaining, allowEmpty: true)
    }

    private static func readFile(name: String, directory: Int32, remaining: Int, allowEmpty: Bool) throws -> Data? {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0, info.st_size >= 0, info.st_size <= remaining,
              allowEmpty || info.st_size > 0 else { throw PanelStickerAtomicShardsError.invalid }
        var data = Data(count: Int(info.st_size))
        var count = 0
        while count < data.count {
            let remainingBytes = data.count - count
            let bytes = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress!.advanced(by: count), remainingBytes) }
            if bytes < 0 && errno == EINTR { continue }
            guard bytes > 0 else { throw PanelStickerAtomicShardsError.io(bytes < 0 ? errno : EIO) }
            count += bytes
        }
        var extra: UInt8 = 0
        let extraCount = Darwin.read(descriptor, &extra, 1)
        guard extraCount == 0 else { throw PanelStickerAtomicShardsError.invalid }
        return data.isEmpty ? nil : data
    }

    private static func digest(_ data: Data) -> Data {
        var result = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &result) }
        return Data(result)
    }

    private static func write(_ data: Data, name: String, directory: Int32) throws {
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw PanelStickerAtomicShardsError.io(errno) }
        defer { close(descriptor) }
        var count = 0
        try data.withUnsafeBytes { bytes in
            while count < data.count {
                let written = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: count), data.count - count)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw PanelStickerAtomicShardsError.io(written < 0 ? errno : EIO) }
                count += written
            }
        }
        guard fsync(descriptor) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
    }

    private static func removeKnownFiles(directory: Int32, name: String) {
        let descriptor = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        for index in 0..<shardCount { _ = unlinkat(descriptor, Self.name(index), 0) }
        let duplicate = dup(descriptor)
        if duplicate >= 0, let pages = fdopendir(duplicate) {
            while let entry = readdir(pages) {
                let page = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if page.hasPrefix("page-"), page.count == 10, page.dropFirst(5).allSatisfy({ $0.isNumber && $0.isASCII }) {
                    _ = unlinkat(descriptor, page, 0)
                }
            }
            closedir(pages)
        } else if duplicate >= 0 {
            close(duplicate)
        }
        _ = unlinkat(descriptor, "manifest", 0)
        _ = unlinkat(descriptor, ".building", 0)
        _ = unlinkat(descriptor, ".lease", 0)
        _ = unlinkat(descriptor, ".reclaimable", 0)
        close(descriptor)
        _ = unlinkat(directory, name, AT_REMOVEDIR)
    }

    private static func reclaim(directory: Int32, name: String) {
        let descriptor = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var marker = stat()
        guard fstatat(descriptor, ".reclaimable", &marker, AT_SYMLINK_NOFOLLOW) == 0,
              (marker.st_mode & S_IFMT) == S_IFREG else { return }
        let lease: Int32?
        do {
            lease = try openLease(directory: descriptor, exclusive: true)
        } catch PanelStickerAtomicShardsError.io(let code) where code == ENOENT {
            lease = nil
        } catch {
            return
        }
        defer { if let lease { flock(lease, LOCK_UN); close(lease) } }
        removeKnownFiles(directory: directory, name: name)
    }

    private static func finishDeletion(directory: Int32, name: String) {
        let descriptor = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (try? validateDirectory(info)) != nil else { return }
        let lease: Int32?
        do {
            lease = try openLease(directory: descriptor, exclusive: true)
        } catch PanelStickerAtomicShardsError.io(let code) where code == ENOENT {
            lease = nil
        } catch {
            return
        }
        defer { if let lease { flock(lease, LOCK_UN); close(lease) } }
        removeKnownFiles(directory: directory, name: name)
    }

    static func cleanAbandoned(_ root: Int32, afterRebuildRename: (() throws -> Void)? = nil) throws {
        let duplicate = dup(root)
        guard duplicate >= 0, let directory = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            throw PanelStickerAtomicShardsError.io(errno)
        }
        defer { closedir(directory) }
        var retained = 0
        var scanned = 0
        while let entry = readdir(directory) {
            scanned += 1
            guard scanned <= 1024 else { throw PanelStickerAtomicShardsError.recoveryRequired }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name.hasPrefix(".deleting-"), UUID(uuidString: String(name.dropFirst(10))) != nil {
                finishDeletion(directory: root, name: name)
                continue
            }
            guard (name.hasPrefix(".pending-") || name.hasPrefix(".rebuild-")), UUID(uuidString: String(name.dropFirst(9))) != nil else { continue }
            let isRebuild = name.hasPrefix(".rebuild-")
            let descriptor = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { retained += 1; continue }
            var marker = stat()
            let isBuilding = fstatat(descriptor, ".building", &marker, AT_SYMLINK_NOFOLLOW) == 0 && (marker.st_mode & S_IFMT) == S_IFREG
            var reclaimable = stat()
            let canReclaim = fstatat(descriptor, ".reclaimable", &reclaimable, AT_SYMLINK_NOFOLLOW) == 0 && (reclaimable.st_mode & S_IFMT) == S_IFREG
            close(descriptor)
            if isRebuild {
                if canReclaim {
                    let deleting = ".deleting-" + UUID().uuidString
                    guard renameatx_np(root, name, root, deleting, UInt32(RENAME_EXCL)) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                    guard fsync(root) == 0 else { throw PanelStickerAtomicShardsError.io(errno) }
                    try afterRebuildRename?()
                    finishDeletion(directory: root, name: deleting)
                }
                continue
            }
            if isBuilding {
                let building = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if building >= 0 {
                    var leaseInfo = stat()
                    if fstatat(building, ".lease", &leaseInfo, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT {
                        removeKnownFiles(directory: root, name: name)
                    } else if let lease = try? openLease(directory: building, exclusive: true) {
                        removeKnownFiles(directory: root, name: name)
                        flock(lease, LOCK_UN)
                        close(lease)
                    }
                    close(building)
                }
                var remaining = stat()
                if fstatat(root, name, &remaining, AT_SYMLINK_NOFOLLOW) == 0 { retained += 1 }
            } else if canReclaim {
                reclaim(directory: root, name: name)
                var remaining = stat()
                if fstatat(root, name, &remaining, AT_SYMLINK_NOFOLLOW) == 0 { retained += 1 }
            } else {
                retained += 1
            }
        }
        if retained >= 8 { throw PanelStickerAtomicShardsError.recoveryRequired }
    }
}
