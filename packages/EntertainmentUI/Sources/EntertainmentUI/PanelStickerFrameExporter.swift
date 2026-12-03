import AppKit
import CommonCrypto
import Darwin
import Foundation
import SwiftSignalKit
import TelegramCore

struct PanelStickerFrameExportState: Equatable {
    var running = false
    var rendered = 0
    var missing = 0
    var total = 0
    var cancelled = false
    var storageLimitReached = false
    var externalConflict = false
    var directory: String?
}

final class PanelStickerFrameExporter {
    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }
    private struct VerifiedFile {
        let data: Data
        let identity: FileIdentity
    }
    private struct DirectoryState {
        let existing: [String: FileIdentity]
        let manifest: FileIdentity
        let marker: FileIdentity
        let pendingId: String?
    }
    private let queue = Queue(name: "PanelStickerFrameExporter", qos: .utility)
    private enum StorageError: Error { case limit, conflict }
    private final class StorageBudget {
        var used: Int64
        let limit: Int64
        var temporary: Int64 = 0
        init(used: Int64, limit: Int64) { self.used = used; self.limit = limit }
        func add(_ bytes: Int) throws {
            guard bytes >= 0, used >= temporary, used - temporary <= limit, Int64(bytes) <= limit - (used - temporary), used <= Int64.max - Int64(bytes) else { throw StorageError.limit }
            used += Int64(bytes)
        }
        func addMetadata(_ bytes: Int) throws {
            let reserve: Int64 = 2_000_000
            guard bytes >= 0, temporary <= reserve, Int64(bytes) <= reserve - temporary,
                  used <= Int64.max - Int64(bytes) else { throw StorageError.limit }
            used += Int64(bytes)
            temporary += Int64(bytes)
        }
        func releaseMetadata(_ bytes: Int64) {
            let amount = min(max(0, bytes), temporary)
            temporary -= amount
            used -= amount
        }
        func release(_ bytes: Int64) { used = max(0, used - max(0, bytes)) }
    }
    private let storageLimit: Int64
    private var storageBudget: StorageBudget?
    private let processingGate: PanelStickerProcessingGate
    private let gateRequest = MetaDisposable()
    private var processingLease: PanelStickerProcessingGate.Lease?
    private let collection = MetaDisposable()
    private let render = MetaDisposable()
    private let stateValue = ValuePromise(PanelStickerFrameExportState(), ignoreRepeated: true)
    private var state = PanelStickerFrameExportState()
    private var files: [TelegramMediaFile] = []
    private var existingFrames: [String: FileIdentity] = [:]
    private var metadataIdentity: (manifest: FileIdentity, marker: FileIdentity)?
    private var position = 0
    private var generation = 0
    private var directory: URL?
    private var directoryDescriptor: Int32 = -1
    private var containerDescriptor: Int32 = -1
    private var completion: ((Bool, PanelStickerFrameExportState) -> Void)?

    init(processingGate: PanelStickerProcessingGate = .shared, storageLimit: Int64 = 1_073_741_824) {
        self.processingGate = processingGate
        self.storageLimit = storageLimit
    }

    deinit {
        gateRequest.dispose()
        processingLease?.release()
        collection.dispose()
        render.dispose()
        if directoryDescriptor >= 0 { flock(directoryDescriptor, LOCK_UN); close(directoryDescriptor) }
        if containerDescriptor >= 0 { flock(containerDescriptor, LOCK_UN); close(containerDescriptor) }
    }

    var progress: Signal<PanelStickerFrameExportState, NoError> { stateValue.get() }

    func cancel() {
        queue.async { [weak self] in
            guard let self, self.state.running else { return }
            self.generation += 1
            self.state.cancelled = true
            self.finish(false)
        }
    }

    func start(directory: URL, collection source: Signal<PanelStickerCollectionSnapshot?, NoError>, renderFrame: @escaping (TelegramMediaFile) -> Signal<CGImage?, NoError>, completion: @escaping (Bool, PanelStickerFrameExportState) -> Void) {
        queue.async { [weak self] in
            guard let self else { Queue.mainQueue().async { completion(false, PanelStickerFrameExportState()) }; return }
            guard !self.state.running else {
                let state = self.state
                Queue.mainQueue().async { completion(false, state) }
                return
            }
            self.generation += 1
            let generation = self.generation
            self.state = PanelStickerFrameExportState(running: true)
            self.stateValue.set(self.state)
            self.directory = directory
            self.completion = completion
            self.gateRequest.set(self.processingGate.acquire(primary: true, callbackQueue: self.queue.queue) { [weak self] lease in
                guard let self, self.generation == generation, self.state.running else { lease.release(); return }
                self.gateRequest.set(nil)
                self.processingLease = lease
                self.collection.set((PanelFirstValuePolicy.apply(source, timeout: 30, queue: self.queue) |> deliverOn(self.queue)).start(next: { [weak self] snapshot in
                guard let self, self.generation == generation else { return }
                guard let snapshot else { self.finish(false); return }
                guard !snapshot.mayBeTruncated else { self.finish(false); return }
                self.files = snapshot.files.sorted {
                    $0.fileId.namespace == $1.fileId.namespace ? $0.fileId.id < $1.fileId.id : $0.fileId.namespace < $1.fileId.namespace
                }
                self.position = 0
                self.state.total = self.files.count
                do {
                    self.containerDescriptor = try Self.lockDirectory(directory)
                    self.storageBudget = StorageBudget(used: 0, limit: self.storageLimit)
                    let ids = self.files.map { "\($0.fileId.namespace)_\($0.fileId.id)" }
                    let selected = try Self.selectGeneration(container: self.containerDescriptor, directory: directory, ids: ids, budget: self.storageBudget!)
                    self.directoryDescriptor = selected.descriptor
                    self.directory = selected.url
                    self.state.directory = selected.url.path
                    self.existingFrames = selected.state.existing
                    if let pendingId = selected.state.pendingId, let index = self.files.firstIndex(where: { "\($0.fileId.namespace)_\($0.fileId.id)" == pendingId }) {
                        let pending = self.files.remove(at: index)
                        self.files.insert(pending, at: 0)
                    }
                    self.metadataIdentity = (selected.state.manifest, selected.state.marker)
                } catch {
                    if case StorageError.limit = error { self.state.storageLimitReached = true }
                    if case StorageError.conflict = error { self.state.externalConflict = true }
                    self.finish(false)
                    return
                }
                self.stateValue.set(self.state)
                self.next(generation: generation, renderFrame: renderFrame)
                }))
            })
        }
    }

    private func next(generation: Int, renderFrame: @escaping (TelegramMediaFile) -> Signal<CGImage?, NoError>) {
        guard self.generation == generation, directory != nil, directoryDescriptor >= 0 else { return }
        guard metadataIsCurrent() else { finish(false); return }
        guard position < files.count else { finish(true); return }
        let file = files[position]
        let id = "\(file.fileId.namespace)_\(file.fileId.id)"
        if let expected = existingFrames[id] {
            if let current = Self.verifiedFrame(directory: directoryDescriptor, id: id), current.identity == expected {
                state.rendered += 1
            } else {
                state.missing += 1
            }
            position += 1
            stateValue.set(state)
            queue.async { [weak self] in self?.next(generation: generation, renderFrame: renderFrame) }
            return
        }
        render.set((renderFrame(file) |> deliverOn(queue)).start(next: { [weak self] image in
            guard let self, self.generation == generation else { return }
            guard self.metadataIsCurrent() else { self.finish(false); return }
            do {
                if let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), let budget = self.storageBudget {
                    guard try Self.publishFrame(data, container: self.containerDescriptor, directory: self.directoryDescriptor, id: id, budget: budget) else { throw StorageError.conflict }
                    self.state.rendered += 1
                } else {
                    if let budget = self.storageBudget { try Self.discardUnavailableIntent(directory: self.directoryDescriptor, id: id, budget: budget) }
                    self.state.missing += 1
                }
            } catch {
                if case StorageError.limit = error { self.state.storageLimitReached = true }
                if case StorageError.conflict = error { self.state.externalConflict = true }
                self.finish(false)
                return
            }
            self.position += 1
            self.stateValue.set(self.state)
            self.queue.async { [weak self] in self?.next(generation: generation, renderFrame: renderFrame) }
        }))
    }

    private func finish(_ success: Bool) {
        state.running = false
        stateValue.set(state)
        collection.set(nil)
        render.set(nil)
        gateRequest.set(nil)
        processingLease?.release()
        processingLease = nil
        files.removeAll()
        existingFrames.removeAll()
        metadataIdentity = nil
        storageBudget = nil
        directory = nil
        if directoryDescriptor >= 0 {
            flock(directoryDescriptor, LOCK_UN)
            close(directoryDescriptor)
            directoryDescriptor = -1
        }
        if containerDescriptor >= 0 {
            flock(containerDescriptor, LOCK_UN)
            close(containerDescriptor)
            containerDescriptor = -1
        }
        let completion = self.completion
        self.completion = nil
        let state = self.state
        Queue.mainQueue().async { completion?(success, state) }
    }

    private static let stagingName = ".telegram-sticker-staging"
    private static let stagingOwner = Data("telegram-sticker-staging-v1".utf8)

    private static func isStagingName(_ name: String) -> Bool {
        name == stagingName || (name.hasPrefix(stagingName + "-") && UUID(uuidString: String(name.dropFirst(stagingName.count + 1))) != nil)
    }

    private static func verifiedStaging(_ directory: Int32, name: String) -> Int32? {
        let fd = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              let owner = readVerified(directory: fd, name: ".owner", limit: 128), owner.data == stagingOwner else { close(fd); return nil }
        return fd
    }

    private static func openStaging(_ directory: Int32) throws -> Int32 {
        for name in try directoryNames(directory) where isStagingName(name) {
            if let fd = verifiedStaging(directory, name: name) { return fd }
        }
        let name = stagingName + "-" + UUID().uuidString
        guard mkdirat(directory, name, S_IRWXU) == 0 else { throw StorageError.conflict }
        let fd = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw StorageError.conflict }
        let owner = openat(fd, ".owner", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard owner >= 0 else { close(fd); throw StorageError.conflict }
        let written = stagingOwner.withUnsafeBytes { Darwin.write(owner, $0.baseAddress, $0.count) }
        let success = written == stagingOwner.count && fsync(owner) == 0 && fsync(fd) == 0
        close(owner)
        guard success else { close(fd); throw StorageError.conflict }
        return fd
    }

    private struct StagingIdentity: Codable {
        let device: UInt64
        let inode: UInt64
    }

    static func publishExclusive(_ data: Data, directory: Int32, name: String) -> Bool {
        guard let staging = try? openStaging(directory) else { return false }
        defer { close(staging) }
        let operation = "op-" + UUID().uuidString
        guard mkdirat(staging, operation, S_IRWXU) == 0 else { return false }
        let op = openat(staging, operation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard op >= 0 else { return false }
        defer { close(op) }
        let receipt = openat(op, "receipt", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard receipt >= 0 else { return false }
        let receiptData = Data(operation.utf8)
        let receiptWritten = receiptData.withUnsafeBytes { Darwin.write(receipt, $0.baseAddress, $0.count) }
        let receiptOK = receiptWritten == receiptData.count && fsync(receipt) == 0 && fsync(op) == 0
        close(receipt)
        guard receiptOK else { return false }
        let descriptor = openat(op, "data", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var created = stat()
        guard fstat(descriptor, &created) == 0,
              let identityData = try? JSONEncoder().encode(StagingIdentity(device: UInt64(created.st_dev), inode: UInt64(created.st_ino))) else { return false }
        let identity = openat(op, "identity", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard identity >= 0 else { return false }
        let identityWritten = identityData.withUnsafeBytes { Darwin.write(identity, $0.baseAddress, $0.count) }
        let identityOK = identityWritten == identityData.count && fsync(identity) == 0 && fsync(op) == 0
        close(identity)
        guard identityOK else { return false }
        let written = data.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        let marker = Data(name.utf8)
        let marked = marker.withUnsafeBytes { fsetxattr(descriptor, "com.telegram.sticker-export.temporary", $0.baseAddress, $0.count, 0, 0) == 0 }
        var named = stat()
        guard written, marked, fsync(descriptor) == 0,
              fstatat(op, "data", &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == created.st_dev, named.st_ino == created.st_ino,
              linkat(op, "data", directory, name, 0) == 0,
              fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == created.st_dev, named.st_ino == created.st_ino,
              fstatat(op, "data", &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == created.st_dev, named.st_ino == created.st_ino,
              unlinkat(op, "data", 0) == 0 else { return false }
        _ = unlinkat(op, "identity", 0)
        _ = unlinkat(op, "receipt", 0)
        _ = unlinkat(staging, operation, AT_REMOVEDIR)
        return true
    }

    private static func lockDirectory(_ directory: URL) throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        let descriptor = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid(),
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw CocoaError(.fileWriteNoPermission) }
        return descriptor
    }

    private static func selectGeneration(container: Int32, directory: URL, ids: [String], budget: StorageBudget) throws -> (descriptor: Int32, url: URL, state: DirectoryState) {
        let name = "frames"
        if mkdirat(container, name, S_IRWXU) != 0 && errno != EEXIST { throw CocoaError(.fileWriteNoPermission) }
        let descriptor = openat(container, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StorageError.conflict }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw StorageError.conflict }
        do {
            try cleanStaging(descriptor)
            try recoverSwaps(descriptor)
            try cleanMarkedTemporaries(descriptor)
            let children = try directoryNames(descriptor)
            try accountStaging(descriptor, budget: budget)
            let metadataNames: Set<String> = [".telegram-sticker-transition", frameIntentName]
            for child in children.filter({ !metadataNames.contains($0) }) + children.filter({ metadataNames.contains($0) }) {
                var entry = stat()
                guard fstatat(descriptor, child, &entry, AT_SYMLINK_NOFOLLOW) == 0 else { throw StorageError.conflict }
                if (entry.st_mode & S_IFMT) == S_IFREG {
                    guard entry.st_size >= 0, entry.st_size <= Int.max else { throw StorageError.limit }
                    if child == ".telegram-sticker-transition" || child == frameIntentName { try budget.addMetadata(Int(entry.st_size)) }
                    else { try budget.add(Int(entry.st_size)) }
                }
            }
            let state = try prepareDirectory(descriptor, ids: ids, budget: budget)
            return (descriptor, directory.appendingPathComponent(name, isDirectory: true), state)
        } catch {
            flock(descriptor, LOCK_UN)
            close(descriptor)
            throw error
        }
    }

    private func metadataIsCurrent() -> Bool {
        guard let metadataIdentity else { return false }
        var manifest = stat()
        var marker = stat()
        return fstatat(directoryDescriptor, "manifest.json", &manifest, AT_SYMLINK_NOFOLLOW) == 0 &&
            fstatat(directoryDescriptor, ".telegram-sticker-export", &marker, AT_SYMLINK_NOFOLLOW) == 0 &&
            (manifest.st_mode & S_IFMT) == S_IFREG && (marker.st_mode & S_IFMT) == S_IFREG &&
            FileIdentity(manifest) == metadataIdentity.manifest && FileIdentity(marker) == metadataIdentity.marker
    }

    private struct Transition: Codable {
        let old: [String]
        let new: [String]
    }

    private struct SwapIntent: Codable {
        let name: String
        let temporary: String
        let originalDevice: UInt64
        let originalInode: UInt64
        let stagedDevice: UInt64
        let stagedInode: UInt64
    }

    private static func recoverSwaps(_ directory: Int32) throws {
        for journal in try directoryNames(directory) where journal.hasPrefix(".telegram-sticker-swap-") && UUID(uuidString: String(journal.dropFirst(".telegram-sticker-swap-".count))) != nil {
            guard let file = readVerified(directory: directory, name: journal, limit: 2048),
                  let intent = try? JSONDecoder().decode(SwapIntent.self, from: file.data),
                  isTemporaryName(intent.temporary), !intent.name.contains("/"), !intent.name.hasPrefix(".") || intent.name == ".telegram-sticker-export" || intent.name == frameIntentName else { continue }
            var target = stat()
            var temporary = stat()
            guard fstatat(directory, intent.name, &target, AT_SYMLINK_NOFOLLOW) == 0 else { throw StorageError.conflict }
            if fstatat(directory, intent.temporary, &temporary, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT,
                      (UInt64(target.st_dev) == intent.stagedDevice && UInt64(target.st_ino) == intent.stagedInode ||
                       UInt64(target.st_dev) == intent.originalDevice && UInt64(target.st_ino) == intent.originalInode),
                      unlinkat(directory, journal, 0) == 0 else { throw StorageError.conflict }
                continue
            }
            let targetStaged = UInt64(target.st_dev) == intent.stagedDevice && UInt64(target.st_ino) == intent.stagedInode
            let targetOriginal = UInt64(target.st_dev) == intent.originalDevice && UInt64(target.st_ino) == intent.originalInode
            let temporaryStaged = UInt64(temporary.st_dev) == intent.stagedDevice && UInt64(temporary.st_ino) == intent.stagedInode
            let temporaryOriginal = UInt64(temporary.st_dev) == intent.originalDevice && UInt64(temporary.st_ino) == intent.originalInode
            if targetOriginal && temporaryStaged || targetStaged && temporaryOriginal {
                guard unlinkat(directory, intent.temporary, 0) == 0 else { throw StorageError.conflict }
            } else if targetStaged {
                guard renameatx_np(directory, intent.temporary, directory, intent.name, UInt32(RENAME_SWAP)) == 0,
                      fstatat(directory, intent.temporary, &temporary, AT_SYMLINK_NOFOLLOW) == 0,
                      UInt64(temporary.st_dev) == intent.stagedDevice, UInt64(temporary.st_ino) == intent.stagedInode,
                      unlinkat(directory, intent.temporary, 0) == 0 else { throw StorageError.conflict }
            } else { throw StorageError.conflict }
            guard unlinkat(directory, journal, 0) == 0 else { throw StorageError.conflict }
        }
    }

    private static func replaceVerified(_ data: Data, directory: Int32, name: String, expected: FileIdentity, beforeSwap: (() -> Void)? = nil) throws {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, FileIdentity(info) == expected else { throw StorageError.conflict }
        let temporary = ".telegram-sticker-update-" + UUID().uuidString
        guard publishExclusive(data, directory: directory, name: temporary),
              fstatat(directory, temporary, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw StorageError.conflict }
        let staged = FileIdentity(info)
        let journal = ".telegram-sticker-swap-" + UUID().uuidString
        let intent = SwapIntent(name: name, temporary: temporary, originalDevice: UInt64(expected.device), originalInode: UInt64(expected.inode), stagedDevice: UInt64(staged.device), stagedInode: UInt64(staged.inode))
        let journalData = try JSONEncoder().encode(intent)
        guard publishExclusive(journalData, directory: directory, name: journal), fsync(directory) == 0 else { throw StorageError.conflict }
        beforeSwap?()
        guard renameatx_np(directory, temporary, directory, name, UInt32(RENAME_SWAP)) == 0 else { throw StorageError.conflict }
        guard fstatat(directory, temporary, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == expected.device, info.st_ino == expected.inode else {
            var current = stat()
            if fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
               current.st_dev == staged.device, current.st_ino == staged.inode,
               renameatx_np(directory, temporary, directory, name, UInt32(RENAME_SWAP)) == 0,
               fstatat(directory, temporary, &current, AT_SYMLINK_NOFOLLOW) == 0,
               current.st_dev == staged.device, current.st_ino == staged.inode {
                _ = unlinkat(directory, temporary, 0)
                _ = unlinkat(directory, journal, 0)
                _ = fsync(directory)
            }
            throw StorageError.conflict
        }
        guard unlinkat(directory, temporary, 0) == 0, unlinkat(directory, journal, 0) == 0 else { throw StorageError.conflict }
        guard fsync(directory) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

#if DEBUG
    static func testReplace(directory: Int32, name: String, data: Data, beforeSwap: @escaping () -> Void) -> Bool {
        guard let original = readVerified(directory: directory, name: name, limit: 1_000_000) else { return false }
        do {
            try replaceVerified(data, directory: directory, name: name, expected: original.identity, beforeSwap: beforeSwap)
            return true
        } catch { return false }
    }
#endif

    private static func prepareDirectory(_ directory: Int32, ids: [String], budget: StorageBudget) throws -> DirectoryState {
        let manifestName = "manifest.json"
        let markerName = ".telegram-sticker-export"
        let journalName = ".telegram-sticker-transition"
        let requested = try JSONEncoder().encode(ids)
        var info = stat()
        let names = try directoryNames(directory).filter { !isTemporaryName($0) && !isStagingName($0) }
        let hasManifest = names.contains(manifestName)
        let hasMarker = names.contains(markerName)
        if !hasManifest || !hasMarker {
            let bootstrap: Transition
            if names.isEmpty {
                bootstrap = Transition(old: [], new: ids)
                let data = try JSONEncoder().encode(bootstrap)
                try budget.addMetadata(data.count)
                guard publishExclusive(data, directory: directory, name: journalName), fsync(directory) == 0 else { throw StorageError.conflict }
            } else {
                guard Set(names).isSubset(of: [manifestName, markerName, journalName]),
                      let journal = readVerified(directory: directory, name: journalName, limit: 2_000_000),
                      let saved = try? JSONDecoder().decode(Transition.self, from: journal.data), saved.old.isEmpty else { throw StorageError.conflict }
                bootstrap = saved
            }
            let bootstrapManifest = try JSONEncoder().encode(bootstrap.new)
            if !hasManifest {
                try budget.add(bootstrapManifest.count)
                guard publishExclusive(bootstrapManifest, directory: directory, name: manifestName) else { throw StorageError.conflict }
            }
            if !hasMarker {
                try budget.add(32)
                guard publishExclusive(digest(bootstrapManifest), directory: directory, name: markerName) else { throw StorageError.conflict }
            }
        }
        guard var manifest = readVerified(directory: directory, name: manifestName, limit: 1_000_000),
              var marker = readVerified(directory: directory, name: markerName, limit: 32),
              let previousIds = try? JSONDecoder().decode([String].self, from: manifest.data) else { throw StorageError.conflict }
        let journal: Transition?
        if fstatat(directory, journalName, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard let file = readVerified(directory: directory, name: journalName, limit: 2_000_000),
                  let parsed = try? JSONDecoder().decode(Transition.self, from: file.data) else { throw StorageError.conflict }
            journal = parsed
        } else {
            guard errno == ENOENT, marker.data == digest(manifest.data) else { throw StorageError.conflict }
            if manifest.data == requested { journal = nil }
            else {
                let transition = Transition(old: previousIds, new: ids)
                let data = try JSONEncoder().encode(transition)
                try budget.addMetadata(data.count)
                guard publishExclusive(data, directory: directory, name: journalName), fsync(directory) == 0 else { throw StorageError.conflict }
                journal = transition
            }
        }
        if let journal {
            let old = try JSONEncoder().encode(journal.old)
            let new = try JSONEncoder().encode(journal.new)
            guard (manifest.data == old || manifest.data == new),
                  (marker.data == digest(old) || marker.data == digest(new)) else { throw StorageError.conflict }
            let keep = Set(journal.new)
            for id in journal.old where !keep.contains(id) {
                let parts = id.split(separator: "_", omittingEmptySubsequences: false)
                guard parts.count == 2, Int32(parts[0]) != nil, Int64(parts[1]) != nil else { throw StorageError.conflict }
                let filename = id + ".png"
                let checksum = id + ".png.sha256"
                let hasFrame = fstatat(directory, filename, &info, AT_SYMLINK_NOFOLLOW) == 0
                if hasFrame {
                    guard let verified = verifiedFrame(directory: directory, id: id), verified.identity == FileIdentity(info),
                          unlinkat(directory, filename, 0) == 0 else { throw StorageError.conflict }
                    budget.release(verified.identity.size)
                } else if errno != ENOENT { throw StorageError.conflict }
                if fstatat(directory, checksum, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                    guard let file = readVerified(directory: directory, name: checksum, limit: 32), file.data.count == 32,
                          file.identity == FileIdentity(info), unlinkat(directory, checksum, 0) == 0 else { throw StorageError.conflict }
                    budget.release(file.identity.size)
                } else if errno != ENOENT { throw StorageError.conflict }
            }
            if manifest.data != new {
                if new.count > manifest.data.count { try budget.add(new.count - manifest.data.count) }
                else { budget.release(Int64(manifest.data.count - new.count)) }
                try replaceVerified(new, directory: directory, name: manifestName, expected: manifest.identity)
                guard let updated = readVerified(directory: directory, name: manifestName, limit: 1_000_000) else { throw StorageError.conflict }
                manifest = updated
            }
            if marker.data != digest(new) {
                try replaceVerified(digest(new), directory: directory, name: markerName, expected: marker.identity)
                guard let updated = readVerified(directory: directory, name: markerName, limit: 32) else { throw StorageError.conflict }
                marker = updated
            }
            guard let journalFile = readVerified(directory: directory, name: journalName, limit: 2_000_000),
                  unlinkat(directory, journalName, 0) == 0, fsync(directory) == 0 else { throw StorageError.conflict }
            budget.releaseMetadata(journalFile.identity.size)
            if new != requested { return try prepareDirectory(directory, ids: ids, budget: budget) }
        }
        guard manifest.data == requested, marker.data == digest(requested) else { throw StorageError.conflict }
        var existing: [String: FileIdentity] = [:]
        let previousSet = Set(previousIds)
        for id in ids {
            if fstatat(directory, id + ".png", &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard previousSet.contains(id), let frame = verifiedFrame(directory: directory, id: id), frame.identity == FileIdentity(info) else { throw StorageError.conflict }
                existing[id] = frame.identity
            } else if errno != ENOENT { throw StorageError.conflict }
        }
        let pendingId = try recoverFrameIntent(directory: directory, ids: ids, budget: budget)
        return DirectoryState(existing: existing, manifest: manifest.identity, marker: marker.identity, pendingId: pendingId)
    }

    private static func verifiedFrame(directory: Int32, id: String) -> VerifiedFile? {
        guard let frame = readVerified(directory: directory, name: id + ".png", limit: 16 * 1024 * 1024),
              let checksum = readVerified(directory: directory, name: id + ".png.sha256", limit: 32),
              checksum.data == digest(frame.data) else { return nil }
        return frame
    }

    private struct FrameIntent: Codable {
        let id: String
        let checksums: [Data]
    }

    private static let frameIntentName = ".telegram-sticker-frame"

    private static let maximumStagingDirectories = 1024

    private static func accountStaging(_ directory: Int32, budget: StorageBudget) throws {
        var scanned = 0
        for stageName in try directoryNames(directory) where isStagingName(stageName) {
            scanned += 1
            guard scanned <= maximumStagingDirectories else { throw StorageError.limit }
            let stage = openat(directory, stageName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard stage >= 0 else { continue }
            try {
                defer { close(stage) }
                for name in try directoryNames(stage) {
                    var info = stat()
                    guard fstatat(stage, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw StorageError.conflict }
                    if (info.st_mode & S_IFMT) == S_IFREG {
                        guard info.st_size >= 0, info.st_size <= Int.max else { throw StorageError.limit }
                        try budget.add(Int(info.st_size))
                    } else if (info.st_mode & S_IFMT) == S_IFDIR {
                        scanned += 1
                        guard scanned <= maximumStagingDirectories else { throw StorageError.limit }
                        let op = openat(stage, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard op >= 0 else { throw StorageError.conflict }
                        try {
                            defer { close(op) }
                            for child in try directoryNames(op) {
                                var entry = stat()
                                guard fstatat(op, child, &entry, AT_SYMLINK_NOFOLLOW) == 0 else { throw StorageError.conflict }
                                if (entry.st_mode & S_IFMT) == S_IFREG {
                                    guard entry.st_size >= 0, entry.st_size <= Int.max else { throw StorageError.limit }
                                    try budget.add(Int(entry.st_size))
                                } else if (entry.st_mode & S_IFMT) == S_IFDIR { throw StorageError.conflict }
                            }
                        }()
                    }
                }
            }()
        }
    }

    private static func cleanStaging(_ directory: Int32) throws {
        var scanned = 0
        for stageName in try directoryNames(directory) where isStagingName(stageName) {
            scanned += 1
            guard scanned <= maximumStagingDirectories else { throw StorageError.limit }
            guard let staging = verifiedStaging(directory, name: stageName) else { continue }
            try {
                defer { close(staging) }
                for name in try directoryNames(staging) where name.hasPrefix("op-") && UUID(uuidString: String(name.dropFirst(3))) != nil {
                    scanned += 1
                    guard scanned <= maximumStagingDirectories else { throw StorageError.limit }
                    let op = openat(staging, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard op >= 0 else { continue }
                    try {
                        defer { close(op) }
                        let names = try directoryNames(op)
                        if Set(names).isSubset(of: ["receipt", "identity", "data"]),
                           let receipt = readVerified(directory: op, name: "receipt", limit: 128), receipt.data == Data(name.utf8) {
                            var dataInfo = stat()
                            let dataExists = fstatat(op, "data", &dataInfo, AT_SYMLINK_NOFOLLOW) == 0
                            if dataExists {
                                guard (dataInfo.st_mode & S_IFMT) == S_IFREG, dataInfo.st_uid == geteuid(),
                                      let identityFile = readVerified(directory: op, name: "identity", limit: 256),
                                      let identity = try? JSONDecoder().decode(StagingIdentity.self, from: identityFile.data),
                                      identity.device == UInt64(dataInfo.st_dev), identity.inode == UInt64(dataInfo.st_ino),
                                      unlinkat(op, "data", 0) == 0 else { return }
                            } else if errno != ENOENT { return }
                            if names.contains("identity") {
                                guard let identityFile = readVerified(directory: op, name: "identity", limit: 256),
                                      (try? JSONDecoder().decode(StagingIdentity.self, from: identityFile.data)) != nil,
                                      unlinkat(op, "identity", 0) == 0 else { return }
                            }
                            _ = unlinkat(op, "receipt", 0)
                            _ = unlinkat(staging, name, AT_REMOVEDIR)
                        }
                    }()
                }
            }()
        }
    }

    private static func isTemporaryName(_ name: String) -> Bool {
        let prefixes = [".telegram-sticker-temporary-", ".telegram-sticker-update-"]
        guard let prefix = prefixes.first(where: { name.hasPrefix($0) }) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private static func cleanMarkedTemporaries(_ directory: Int32) throws {
        for name in try directoryNames(directory) where isTemporaryName(name) {
            let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            var info = stat()
            let expected = Data(name.utf8)
            var value = Data(count: expected.count)
            let length = value.withUnsafeMutableBytes { bytes in
                fgetxattr(fd, "com.telegram.sticker-export.temporary", bytes.baseAddress, bytes.count, 0, 0)
            }
            var named = stat()
            if fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
               length == expected.count, value == expected,
               fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
               info.st_dev == named.st_dev, info.st_ino == named.st_ino {
                _ = unlinkat(directory, name, 0)
            }
            close(fd)
        }
    }

    private static func discardUnavailableIntent(directory: Int32, id: String, budget: StorageBudget) throws {
        guard let (intent, file) = try readFrameIntent(directory: directory) else { return }
        guard intent.id == id else { throw StorageError.conflict }
        var info = stat()
        guard fstatat(directory, id + ".png", &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw StorageError.conflict }
        let name = id + ".png.sha256"
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard let checksum = readVerified(directory: directory, name: name, limit: 32),
                  intent.checksums.contains(checksum.data), checksum.identity == FileIdentity(info),
                  unlinkat(directory, name, 0) == 0 else { throw StorageError.conflict }
            budget.release(checksum.identity.size)
        } else if errno != ENOENT { throw StorageError.conflict }
        guard unlinkat(directory, frameIntentName, 0) == 0 else { throw StorageError.conflict }
        budget.releaseMetadata(file.identity.size)
    }

    private static func readFrameIntent(directory: Int32) throws -> (FrameIntent, VerifiedFile)? {
        var info = stat()
        if fstatat(directory, frameIntentName, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw StorageError.conflict }
            return nil
        }
        guard let file = readVerified(directory: directory, name: frameIntentName, limit: 512),
              let intent = try? JSONDecoder().decode(FrameIntent.self, from: file.data),
              intent.checksums.count > 0, intent.checksums.count <= 2,
              intent.checksums.allSatisfy({ $0.count == 32 }) else { throw StorageError.conflict }
        let parts = intent.id.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 2, Int32(parts[0]) != nil, Int64(parts[1]) != nil else { throw StorageError.conflict }
        return (intent, file)
    }

    private static func recoverFrameIntent(directory: Int32, ids: [String], budget: StorageBudget) throws -> String? {
        guard let (intent, file) = try readFrameIntent(directory: directory) else { return nil }
        let frameName = intent.id + ".png"
        let checksumName = frameName + ".sha256"
        var info = stat()
        let frameExists = fstatat(directory, frameName, &info, AT_SYMLINK_NOFOLLOW) == 0
        if !frameExists && errno != ENOENT { throw StorageError.conflict }
        if frameExists {
            guard let frame = verifiedFrame(directory: directory, id: intent.id),
                  intent.checksums.contains(digest(frame.data)) else { throw StorageError.conflict }
        } else if !ids.contains(intent.id) {
            if fstatat(directory, checksumName, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard let checksum = readVerified(directory: directory, name: checksumName, limit: 32),
                      intent.checksums.contains(checksum.data), checksum.identity == FileIdentity(info),
                      unlinkat(directory, checksumName, 0) == 0 else { throw StorageError.conflict }
                budget.release(checksum.identity.size)
            } else if errno != ENOENT { throw StorageError.conflict }
        } else {
            return intent.id
        }
        guard unlinkat(directory, frameIntentName, 0) == 0 else { throw StorageError.conflict }
        budget.releaseMetadata(file.identity.size)
        return nil
    }

    private static func publishFrame(_ data: Data, container: Int32, directory: Int32, id: String, budget: StorageBudget) throws -> Bool {
        let checksum = digest(data)
        let checksumName = id + ".png.sha256"
        let pending = try readFrameIntent(directory: directory)
        let existing = readVerified(directory: directory, name: checksumName, limit: 32)
        if let (intent, file) = pending {
            guard intent.id == id, existing.map({ intent.checksums.contains($0.data) }) ?? true else { return false }
            let next = FrameIntent(id: id, checksums: existing.map { [$0.data, checksum] } ?? [checksum])
            let bytes = try JSONEncoder().encode(next)
            if bytes.count > file.data.count { try budget.addMetadata(bytes.count - file.data.count) }
            else { budget.releaseMetadata(Int64(file.data.count - bytes.count)) }
            try replaceVerified(bytes, directory: directory, name: frameIntentName, expected: file.identity)
        } else {
            guard existing == nil else { return false }
            let bytes = try JSONEncoder().encode(FrameIntent(id: id, checksums: [checksum]))
            try budget.addMetadata(bytes.count)
            guard publishExclusive(bytes, directory: directory, name: frameIntentName), fsync(directory) == 0 else { return false }
        }
        if let existing {
            if existing.data != checksum { try replaceVerified(checksum, directory: directory, name: checksumName, expected: existing.identity) }
        } else {
            try budget.add(checksum.count)
            guard publishExclusive(checksum, directory: directory, name: checksumName) else { return false }
        }
        try budget.add(data.count)
        guard publishExclusive(data, directory: directory, name: id + ".png"),
              let result = verifiedFrame(directory: directory, id: id), result.data == data,
              let (_, file) = try readFrameIntent(directory: directory),
              unlinkat(directory, frameIntentName, 0) == 0, fsync(directory) == 0 else { return false }
        budget.releaseMetadata(file.identity.size)
        return true
    }

    private static func readVerified(directory: Int32, name: String, limit: Int) -> VerifiedFile? {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var before = stat()
        guard fstat(descriptor, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_uid == geteuid(), before.st_size >= 0, before.st_size <= off_t(limit) else { return nil }
        var result = Data(count: Int(before.st_size))
        let readAll = result.withUnsafeMutableBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        var after = stat()
        var named = stat()
        guard readAll, fstat(descriptor, &after) == 0,
              fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              named.st_dev == after.st_dev, named.st_ino == after.st_ino, (named.st_mode & S_IFMT) == S_IFREG else { return nil }
        return VerifiedFile(data: result, identity: FileIdentity(after))
    }

    private static func isEmptyDirectory(_ descriptor: Int32) throws -> Bool {
        try directoryNames(descriptor).isEmpty
    }

    private static func directoryNames(_ descriptor: Int32) throws -> [String] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0, let directory = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }
            throw CocoaError(.fileReadUnknown)
        }
        defer { closedir(directory) }
        var names: [String] = []
        rewinddir(directory)
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." {
                guard names.count < 26_000 else { throw StorageError.limit }
                names.append(name)
            }
            errno = 0
        }
        guard errno == 0 else { throw CocoaError(.fileReadUnknown) }
        return names
    }

    private static func digest(_ data: Data) -> Data {
        var result = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in _ = CC_SHA256(bytes.baseAddress, CC_LONG(bytes.count), &result) }
        return Data(result)
    }
}
