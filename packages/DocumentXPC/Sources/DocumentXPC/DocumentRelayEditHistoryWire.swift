import Foundation

public struct DocumentRelayEditVersion: Equatable {
    public let version: Int64
    public let text: String
    public let editDate: Date?

    public init(version: Int64, text: String, editDate: Date?) {
        self.version = version
        self.text = text
        self.editDate = editDate
    }
}

public struct DocumentRelayEditHistoryPage: Equatable {
    public let accountId: Int64
    public let peerId: Int64
    public let messageId: Int32
    public let versions: [DocumentRelayEditVersion]
    public let hasMore: Bool
    public let nextVersion: Int64

    public init(accountId: Int64, peerId: Int64, messageId: Int32, versions: [DocumentRelayEditVersion],
                hasMore: Bool, nextVersion: Int64) {
        self.accountId = accountId
        self.peerId = peerId
        self.messageId = messageId
        self.versions = versions
        self.hasMore = hasMore
        self.nextVersion = nextVersion
    }

    func matches(accountId: Int64, peerId: Int64, messageId: Int32, afterVersion: Int64, limit: Int) -> Bool {
        self.accountId == accountId && self.peerId == peerId && self.messageId == messageId
            && versions.count <= limit && (!hasMore || versions.count == limit)
            && (versions.first.map { $0.version > afterVersion } ?? (nextVersion == afterVersion))
    }
}

public enum DocumentRelayEditHistoryWire {
    public static let maximumVersions = 40
    public static let maximumInputBytes = DocumentRelayArchiveWire.maximumInputBytes
    private static let magic = Data([68, 79, 67, 69, 68, 73, 84, 1])

    public static func encode(_ page: DocumentRelayEditHistoryPage) -> Data? {
        guard isValid(page) else { return nil }
        var writer = DocumentWireWriter(data: magic)
        writer.historyInteger(page.accountId)
        writer.historyInteger(page.peerId)
        writer.integer(Int(page.messageId))
        writer.historyInteger(page.nextVersion)
        writer.integer(page.hasMore ? 1 : 0)
        writer.integer(page.versions.count)
        for version in page.versions {
            writer.historyInteger(version.version)
            writer.number(version.editDate?.timeIntervalSince1970 ?? 0)
            writer.string(version.text)
        }
        return writer.data.count <= maximumInputBytes ? writer.data : nil
    }

    static func decode(_ data: Data) -> DocumentRelayEditHistoryPage? {
        guard data.count <= maximumInputBytes, data.starts(with: magic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let accountId = try reader.historyInteger()
            let peerId = try reader.historyInteger()
            guard let messageId = Int32(exactly: try reader.integer()) else { throw DocumentWireError.invalid }
            let nextVersion = try reader.historyInteger()
            let hasMore = try reader.integer()
            let count = try reader.integer()
            guard hasMore <= 1, count <= maximumVersions else { throw DocumentWireError.invalid }
            var versions: [DocumentRelayEditVersion] = []
            for _ in 0..<count {
                let version = try reader.historyInteger()
                let timestamp = try reader.number()
                let text = try reader.string(limit: DocumentRelayArchiveWire.maximumTextBytes)
                versions.append(.init(version: version, text: text,
                                      editDate: timestamp == 0 ? nil : Date(timeIntervalSince1970: timestamp)))
            }
            let page = DocumentRelayEditHistoryPage(accountId: accountId, peerId: peerId, messageId: messageId,
                                                    versions: versions, hasMore: hasMore == 1, nextVersion: nextVersion)
            guard reader.offset == data.count, isValid(page) else { throw DocumentWireError.invalid }
            return page
        }
    }

    private static func isValid(_ page: DocumentRelayEditHistoryPage) -> Bool {
        guard page.accountId > 0, page.peerId != 0, page.peerId != Int64.min, page.messageId > 0,
              page.nextVersion >= 0, page.versions.count <= maximumVersions,
              page.versions.last.map({ $0.version == page.nextVersion }) ?? !page.hasMore else { return false }
        var previous: Int64 = 0
        for version in page.versions {
            guard version.version > previous, version.text.utf8.count <= DocumentRelayArchiveWire.maximumTextBytes else { return false }
            if let date = version.editDate {
                let timestamp = date.timeIntervalSince1970
                guard timestamp.isFinite, timestamp > 0, timestamp < 253_402_300_800 else { return false }
            } else if version.version != 1 {
                return false
            }
            previous = version.version
        }
        return true
    }
}

private extension DocumentWireWriter {
    mutating func historyInteger(_ value: Int64) {
        let bits = UInt64(bitPattern: value)
        integer(Int(UInt32(truncatingIfNeeded: bits)))
        integer(Int(bits >> 32))
    }
}

private extension DocumentWireReader {
    mutating func historyInteger() throws -> Int64 {
        let low = UInt64(try integer())
        let high = UInt64(try integer())
        return Int64(bitPattern: (high << 32) | low)
    }
}
