import Foundation
import DocumentXPC

enum DocumentRelayArchivePeersParser {
    private struct Page: Decodable {
        let archiveScope: String
        let peerIds: [Int64]
        let hasMore: Bool
        let nextCursor: String?
        let paginationVersion: Int
        let deferredPeerTokens: [String]?

        private enum CodingKeys: String, CodingKey { case archiveScope, peerIds, hasMore, nextCursor, paginationVersion, deferredPeerTokens }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            archiveScope = try fields.decode(String.self, forKey: .archiveScope)
            peerIds = try fields.decode([Int64].self, forKey: .peerIds)
            hasMore = try fields.decode(Bool.self, forKey: .hasMore)
            guard fields.contains(.nextCursor) else { throw DecodingError.keyNotFound(CodingKeys.nextCursor, .init(codingPath: decoder.codingPath, debugDescription: "Missing cursor")) }
            nextCursor = try fields.decodeIfPresent(String.self, forKey: .nextCursor)
            paginationVersion = try fields.decode(Int.self, forKey: .paginationVersion)
            if paginationVersion == 2 {
                deferredPeerTokens = try fields.decode([String].self, forKey: .deferredPeerTokens)
            } else {
                guard !fields.contains(.deferredPeerTokens) else { throw DecodingError.dataCorruptedError(forKey: .deferredPeerTokens, in: fields, debugDescription: "Unexpected deferred tokens") }
                deferredPeerTokens = nil
            }
        }
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayArchivePeersWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let page = try? decoder.decode(Page.self, from: data), page.archiveScope == "account-v1", (1...2).contains(page.paginationVersion) else { return nil }
        return DocumentRelayArchivePeersWire.encode(.init(peerIds: page.peerIds, hasMore: page.hasMore, nextCursor: page.nextCursor,
                                                          paginationVersion: page.paginationVersion, deferredPeerTokens: page.deferredPeerTokens ?? []))
    }
}

enum DocumentRelayArchivePeersErrorParser {
    private struct ErrorPage: Decodable {
        let error: String
        let restartScan: Bool
        let retainRetry: Bool?
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayArchivePeersErrorWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let page = try? decoder.decode(ErrorPage.self, from: data), page.restartScan else { return nil }
        if page.error == "invalid archive cursor" { return DocumentRelayArchivePeersErrorWire.restartReply() }
        if page.error == "invalid archive retry token", page.retainRetry == true { return DocumentRelayArchivePeerRetryWire.retainRestartReply() }
        return nil
    }
}
