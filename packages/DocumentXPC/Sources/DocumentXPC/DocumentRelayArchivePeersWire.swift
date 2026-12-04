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

public struct DocumentRelayArchivePeerRetryToken: Equatable, Hashable {
    public let token: String
    public let accountId: Int64

    public init(token: String, accountId: Int64) {
        self.token = token
        self.accountId = accountId
    }

    var isValid: Bool { accountId > 0 && DocumentRelayArchivePeersWire.validRetryToken(token) }
}

public struct DocumentRelayArchivePeersDeferredOptions: Equatable {
    public let capacity: Int
    public let knownRetry: [DocumentRelayArchivePeerRetryToken]

    public init(capacity: Int, knownRetry: [DocumentRelayArchivePeerRetryToken]) {
        self.capacity = capacity
        self.knownRetry = knownRetry
    }

    func isValid(accountId: Int64) -> Bool {
        guard (0...DocumentRelayArchivePeersWire.maximumPeers).contains(capacity),
              knownRetry.count <= DocumentRelayArchivePeersWire.maximumPeers - capacity,
              knownRetry.allSatisfy({ $0.isValid && $0.accountId == accountId }) else { return false }
        return Set(knownRetry).count == knownRetry.count
    }
}

public struct DocumentRelayArchivePeersPage: Equatable {
    public let peerIds: [Int64]
    public let hasMore: Bool
    public let nextCursor: String?
    public let paginationVersion: Int
    public let deferredPeerTokens: [String]

    public init(peerIds: [Int64], hasMore: Bool, nextCursor: String?, paginationVersion: Int = 1, deferredPeerTokens: [String] = []) {
        self.peerIds = peerIds
        self.hasMore = hasMore
        self.nextCursor = nextCursor
        self.paginationVersion = paginationVersion
        self.deferredPeerTokens = deferredPeerTokens
    }

    public func cursor(accountId: Int64) -> DocumentRelayArchivePeersCursor? {
        guard let nextCursor, accountId > 0 else { return nil }
        return DocumentRelayArchivePeersCursor(token: nextCursor, accountId: accountId)
    }

    public func retryTokens(accountId: Int64) -> [DocumentRelayArchivePeerRetryToken]? {
        guard accountId > 0 else { return nil }
        return deferredPeerTokens.map { .init(token: $0, accountId: accountId) }
    }

    func matches(limit: Int, previous: String?, deferred: DocumentRelayArchivePeersDeferredOptions? = nil) -> Bool {
        (1...DocumentRelayArchivePeersWire.maximumPeers).contains(limit)
            && paginationVersion == (deferred == nil ? 1 : 2)
            && peerIds.count + deferredPeerTokens.count <= limit
            && (nextCursor == nil || nextCursor != previous)
            && (deferred.map { options in
                deferredPeerTokens.count <= options.capacity
                    && Set(deferredPeerTokens).isDisjoint(with: Set(options.knownRetry.map(\.token)))
            } ?? deferredPeerTokens.isEmpty)
    }
}

public enum DocumentRelayArchivePeersWire {
    public static let maximumInputBytes = 16 * 1024
    public static let maximumPeers = 100
    private static let maximumReplyBytes = 8192
    private static let maximumCursorBytes = 256
    private static let magic = Data([68, 79, 67, 80, 69, 69, 82, 1])
    private static let deferredMagic = Data([68, 79, 67, 80, 69, 69, 82, 2])

    static func validCursor(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.prefix(maximumCursorBytes + 1).count <= maximumCursorBytes && token.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validRetryToken(_ token: String) -> Bool {
        token.utf8.count == 34 && validCursor(token)
    }

    private static func valid(_ page: DocumentRelayArchivePeersPage) -> Bool {
        guard (1...2).contains(page.paginationVersion), page.peerIds.count <= maximumPeers,
              page.deferredPeerTokens.count <= maximumPeers - page.peerIds.count,
              page.paginationVersion == 2 || page.deferredPeerTokens.isEmpty,
              page.deferredPeerTokens.allSatisfy(validRetryToken),
              Set(page.deferredPeerTokens).count == page.deferredPeerTokens.count,
              page.hasMore == (page.nextCursor != nil), page.nextCursor.map(validCursor) ?? true else { return false }
        var previous: Int64?
        for peer in page.peerIds {
            guard peer != 0, peer != Int64.min, previous.map({ peer > $0 }) ?? true else { return false }
            previous = peer
        }
        return true
    }

    public static func encode(_ page: DocumentRelayArchivePeersPage) -> Data? {
        guard valid(page) else { return nil }
        var writer = DocumentWireWriter(data: page.paginationVersion == 2 ? deferredMagic : magic)
        writer.integer(page.hasMore ? 1 : 0)
        writer.integer(page.peerIds.count)
        writer.string(page.nextCursor ?? "")
        for peer in page.peerIds {
            let bits = UInt64(bitPattern: peer)
            writer.integer(Int(UInt32(truncatingIfNeeded: bits)))
            writer.integer(Int(bits >> 32))
        }
        if page.paginationVersion == 2 {
            writer.integer(page.deferredPeerTokens.count)
            for token in page.deferredPeerTokens { writer.string(token) }
        }
        return writer.data.count <= maximumReplyBytes ? writer.data : nil
    }

    static func decode(_ data: Data) -> DocumentRelayArchivePeersPage? {
        let version = data.starts(with: magic) ? 1 : (data.starts(with: deferredMagic) ? 2 : 0)
        guard data.count <= maximumReplyBytes, version != 0 else { return nil }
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
            var deferred: [String] = []
            if version == 2 {
                let deferredCount = try reader.integer()
                guard deferredCount <= maximumPeers - count else { throw DocumentWireError.invalid }
                deferred.reserveCapacity(deferredCount)
                for _ in 0..<deferredCount { deferred.append(try reader.string(limit: 34)) }
            }
            let page = DocumentRelayArchivePeersPage(peerIds: peers, hasMore: hasMore == 1, nextCursor: cursor.isEmpty ? nil : cursor,
                                                     paginationVersion: version, deferredPeerTokens: deferred)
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
