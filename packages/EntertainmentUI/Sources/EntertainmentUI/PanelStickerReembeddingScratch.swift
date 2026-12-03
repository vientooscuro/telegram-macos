import Darwin
import Foundation
import DocumentXPC

final class PanelStickerReembeddingScratch {
    private static let maximumDirectories = 16
    private static let maximumBytes = 256 * 1024 * 1024
    private static let maximumScannedEntries = 200000
    let directory: URL
    private let name: String
    private let rootFD: Int32
    private let directoryFD: Int32
    private let leaseFD: Int32
    private(set) var count = 0
    private var totalBytes = 0

    init(root: URL? = nil) throws {
        let root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("telegram-sticker-index-scratch-v2", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, Self.privateDirectory(rootInfo) else {
            close(rootFD)
            throw PanelStickerIndexBuilderError.unreadableCache
        }
        let lock = openat(rootFD, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { close(rootFD); throw PanelStickerIndexBuilderError.unreadableCache }
        defer { close(lock) }
        guard Self.privateFile(lock), flock(lock, LOCK_EX | LOCK_NB) == 0 else { close(rootFD); throw PanelStickerIndexBuilderError.busy }
        defer { flock(lock, LOCK_UN) }
        do {
            try Self.clean(rootFD)
            let name = "work-" + UUID().uuidString
            guard mkdirat(rootFD, name, S_IRWXU) == 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
            let directoryFD = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directoryFD >= 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
            let leaseFD = openat(directoryFD, ".lease", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard leaseFD >= 0 else { close(directoryFD); throw PanelStickerIndexBuilderError.unreadableCache }
            guard Self.privateFile(leaseFD), flock(leaseFD, LOCK_SH | LOCK_NB) == 0 else {
                close(leaseFD)
                close(directoryFD)
                throw PanelStickerIndexBuilderError.busy
            }
            self.directory = root.appendingPathComponent(name, isDirectory: true)
            self.name = name
            self.rootFD = rootFD
            self.directoryFD = directoryFD
            self.leaseFD = leaseFD
        } catch {
            close(rootFD)
            throw error
        }
    }

    func append(_ data: Data) throws {
        guard count < 12000, (5...DocumentStickerPageLimits.maximumBytes).contains(data.count),
              data.count <= Self.maximumBytes - totalBytes else { throw PanelStickerIndexBuilderError.indexTooLarge }
        let descriptor = openat(directoryFD, Self.pageName(count), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
        defer { close(descriptor) }
        var offset = 0
        do {
            try data.withUnsafeBytes { bytes in
                while offset < bytes.count {
                    let written = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
                    offset += written
                }
            }
            count += 1
            totalBytes += data.count
        } catch {
            _ = unlinkat(directoryFD, Self.pageName(count), 0)
            throw error
        }
    }

    func forEach(_ consume: (Data) throws -> Void) throws {
        for position in 0..<count { try consume(read(position)) }
    }

    func read(_ position: Int) throws -> Data {
        guard (0..<count).contains(position) else { throw PanelStickerIndexBuilderError.invalidIndex }
        let descriptor = openat(directoryFD, Self.pageName(position), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, Self.privateRegular(info),
              (5...DocumentStickerPageLimits.maximumBytes).contains(Int(info.st_size)) else { throw PanelStickerIndexBuilderError.unreadableCache }
        var data = Data(count: Int(info.st_size))
        var offset = 0
        try data.withUnsafeMutableBytes { bytes in
            while offset < bytes.count {
                let received = Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if received < 0 && errno == EINTR { continue }
                guard received > 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
                offset += received
            }
        }
        var extra: UInt8 = 0
        guard Darwin.read(descriptor, &extra, 1) == 0 else { throw PanelStickerIndexBuilderError.unreadableCache }
        return data
    }

    deinit {
        let lock = openat(rootFD, ".lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if lock >= 0 {
            if Self.privateFile(lock), flock(lock, LOCK_EX | LOCK_NB) == 0 {
                flock(leaseFD, LOCK_UN)
                Self.remove(rootFD, name: name, directoryFD: directoryFD)
                flock(lock, LOCK_UN)
            }
            close(lock)
        }
        close(leaseFD)
        close(directoryFD)
        close(rootFD)
    }

    private static func privateDirectory(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    private static func privateRegular(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    private static func privateFile(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && privateRegular(info)
    }

    private static func pageName(_ position: Int) -> String { String(format: "page-%05d", position) }

    private static func clean(_ rootFD: Int32) throws {
        let duplicate = dup(rootFD)
        guard duplicate >= 0, let root = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            throw PanelStickerIndexBuilderError.unreadableCache
        }
        defer { closedir(root) }
        var retained = 0
        var scanned = 0
        while let entry = readdir(root) {
            scanned += 1
            guard scanned <= maximumScannedEntries else { throw PanelStickerIndexBuilderError.busy }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name.hasPrefix("work-"), UUID(uuidString: String(name.dropFirst(5))) != nil else { continue }
            let child = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { retained += 1; continue }
            var info = stat()
            guard fstat(child, &info) == 0, privateDirectory(info) else { close(child); retained += 1; continue }
            let lease = openat(child, ".lease", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if lease < 0 && errno == ENOENT {
                remove(rootFD, name: name, directoryFD: child)
            } else if lease >= 0 {
                if privateFile(lease), flock(lease, LOCK_EX | LOCK_NB) == 0 {
                    remove(rootFD, name: name, directoryFD: child)
                    flock(lease, LOCK_UN)
                }
                close(lease)
            }
            close(child)
            var remaining = stat()
            if fstatat(rootFD, name, &remaining, AT_SYMLINK_NOFOLLOW) == 0 { retained += 1 }
        }
        guard retained < maximumDirectories else { throw PanelStickerIndexBuilderError.busy }
    }

    private static func remove(_ rootFD: Int32, name: String, directoryFD: Int32) {
        let duplicate = dup(directoryFD)
        guard duplicate >= 0, let entries = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            return
        }
        var scanned = 0
        while let entry = readdir(entries) {
            scanned += 1
            if scanned > 12004 { break }
            let item = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if item == ".lease" || (item.hasPrefix("page-") && item.count == 10 && item.dropFirst(5).allSatisfy({ $0.isNumber && $0.isASCII })) {
                _ = unlinkat(directoryFD, item, 0)
            }
        }
        closedir(entries)
        _ = unlinkat(rootFD, name, AT_REMOVEDIR)
    }
}
