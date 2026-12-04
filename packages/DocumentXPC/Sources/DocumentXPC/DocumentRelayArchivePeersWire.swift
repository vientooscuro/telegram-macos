import Foundation

public struct DocumentRelayArchivePeersCursor: Equatable {
    public let token: String
    public let accountId: Int64

    public init(token: String, accountId: Int64) {
        self.token = token
        self.accountId = accountId
    }

    var isValid: Bool {
        accountId > 0 && DocumentRelayArchivePeersWire.validCursor(token)
    }
}

public struct DocumentRelayArchivePeersPage: Equatable {
    public let peerIds: [Int64]
    public let hasMore: Bool
    public let nextCursor: String?

    public init(peerIds: [Int64], hasMore: Bool, nextCursor: String?) {
        self.peerIds = peerIds
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }

    public func cursor(accountId: Int64) -> DocumentRelayArchivePeersCursor? {
        guard let nextCursor, accountId > 0 else { return nil }
        return DocumentRelayArchivePeersCursor(token: nextCursor, accountId: accountId)
    }

    func matches(limit: Int, previous: String?) -> Bool {
        (1...DocumentRelayArchivePeersWire.maximumPeers).contains(limit)
            && peerIds.count <= limit && (nextCursor == nil || nextCursor != previous)
    }
}

public enum DocumentRelayArchivePeersWire {
    public static let maximumInputBytes = 16 * 1024
    public static let maximumPeers = 100
    private static let maximumReplyBytes = 8192
    private static let maximumCursorBytes = 256
    private static let magic = Data([68, 79, 67, 80, 69, 69, 82, 1])

    static func validCursor(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.prefix(maximumCursorBytes + 1).count <= maximumCursorBytes && token.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func valid(_ page: DocumentRelayArchivePeersPage) -> Bool {
        guard page.peerIds.count <= maximumPeers, page.hasMore == (page.nextCursor != nil),
              page.nextCursor.map(validCursor) ?? true else { return false }
        var previous: Int64?
        for peer in page.peerIds {
            guard peer != 0, peer != Int64.min, previous.map({ peer > $0 }) ?? true else { return false }
            previous = peer
        }
        return true
    }

    public static func encode(_ page: DocumentRelayArchivePeersPage) -> Data? {
        guard valid(page) else { return nil }
        var writer = DocumentWireWriter(data: magic)
        writer.integer(page.hasMore ? 1 : 0)
        writer.integer(page.peerIds.count)
        writer.string(page.nextCursor ?? "")
        for peer in page.peerIds {
            let bits = UInt64(bitPattern: peer)
            writer.integer(Int(UInt32(truncatingIfNeeded: bits)))
            writer.integer(Int(bits >> 32))
        }
        return writer.data.count <= maximumReplyBytes ? writer.data : nil
    }

    static func decode(_ data: Data) -> DocumentRelayArchivePeersPage? {
        guard data.count <= maximumReplyBytes, data.starts(with: magic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let hasMore = try reader.integer()
            let count = try reader.integer()
            guard hasMore <= 1, count <= maximumPeers else { throw DocumentWireError.invalid }
            let cursor = try reader.string(limit: maximumCursorBytes)
            var peers: [Int64] = []
            peers.reserveCapacity(count)
            for _ in 0..<count {
                let low = UInt64(try reader.integer())
                let high = UInt64(try reader.integer())
                peers.append(Int64(bitPattern: (high << 32) | low))
            }
            let page = DocumentRelayArchivePeersPage(peerIds: peers, hasMore: hasMore == 1, nextCursor: cursor.isEmpty ? nil : cursor)
            guard reader.offset == data.count, valid(page) else { throw DocumentWireError.invalid }
            return page
        }
    }
}

public enum DocumentRelayArchivePeersErrorWire {
    public static let maximumInputBytes = 1024
    private static let restart = Data([68, 79, 67, 80, 69, 82, 82, 1])

    public static func restartReply() -> Data { restart }
    static func isRestart(_ data: Data) -> Bool { data == restart }
}
