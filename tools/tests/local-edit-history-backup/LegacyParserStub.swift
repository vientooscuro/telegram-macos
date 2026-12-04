import Darwin
import Foundation
import TelegramCore

func syntheticLegacyPage(file: FileHandle, offset: Int64, expected: LocalEditLegacyParser.Identity?) -> LocalEditLegacyParser.Page? {
    do {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_size > 0, info.st_size <= 32 * 1024 * 1024 else { return nil }
        let identity = LocalEditLegacyParser.Identity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
        guard expected == nil || expected == identity else { return nil }
        var bytes = Data(count: Int(info.st_size))
        let readCount = bytes.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard readCount == bytes.count else { return nil }
        let records = try JSONDecoder().decode([MessageSavingRecord].self, from: bytes)
        let start = Int(offset) * 128
        guard start <= records.count else { return nil }
        let end = min(start + 128, records.count)
        let payload = try records[start..<end].map { try JSONEncoder().encode($0) }
        let complete = end == records.count
        return .init(identity: identity, nextOffset: complete ? identity.size : offset + 1, continuation: complete ? 4 : 3, complete: complete, records: payload)
    } catch { return nil }
}

func installSyntheticLegacyParser() {
    LocalEditLegacyParser.install { file, offset, expected, _, completion in
        completion(syntheticLegacyPage(file: file, offset: offset, expected: expected))
        return {}
    }
}

func awaitLegacy(_ journal: LocalEditHistoryJournal) -> Bool {
    for _ in 0..<1000 {
        if journal.flush() { return true }
        usleep(10_000)
    }
    return false
}
