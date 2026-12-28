import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum DocumentRelayArchivePeer: Equatable {
    case user(Int64)
    case group(Int64)
    case channel(Int64)

    var markedId: Int64? {
        switch self {
        case let .user(id):
            return id > 0 ? id : nil
        case let .group(id):
            return id > 0 ? -id : nil
        case let .channel(id):
            let marker: Int64 = 1_000_000_000_000
            return id > 0 && id <= Int64.max - marker ? -(marker + id) : nil
        }
    }
}

enum DocumentRelayArchiveRequest {
    static func make(origin: URL, token: String, accountId: Int64, peer: DocumentRelayArchivePeer, limit: Int, offset: Int, useKeyset: Bool = false, cursor: DocumentRelayArchiveCursor? = nil, allowShortPages: Bool = false) -> URLRequest? {
        guard accountId > 0, let peerId = peer.markedId,
              (1 ... DocumentRelayArchiveWire.maximumMessages).contains(limit),
              (0 ... DocumentRelayArchiveWire.maximumOffset - limit).contains(offset),
              cursor == nil || (useKeyset && cursor?.isValid == true && cursor?.accountId == accountId && cursor?.peerId == peerId),
              !useKeyset || (offset == 0) == (cursor == nil) else { return nil }
        var query: [URLQueryItem] = [
            URLQueryItem(name: "peer", value: String(peerId)),
            URLQueryItem(name: "tg_user_id", value: String(accountId)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "deleted_only", value: "1"),
            URLQueryItem(name: "media_revisions", value: "1"),
        ]
        if allowShortPages { query.append(URLQueryItem(name: "short_page", value: "1")) }
        if useKeyset {
            query.append(URLQueryItem(name: "paging", value: "keyset"))
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor.token)) }
        }
        return make(origin: origin, token: token, path: "/v1/archive-messages", query: query)
    }

    static func makeMedia(origin: URL, token: String, accountId: Int64, peer: DocumentRelayArchivePeer, messageId: Int32, revision: String? = nil) -> URLRequest? {
        guard accountId > 0, let peerId = peer.markedId, messageId > 0, revision.map(DocumentRelayArchiveMedia.validRevision) != false else { return nil }
        var query = [
                  URLQueryItem(name: "peer", value: String(peerId)),
                  URLQueryItem(name: "tg_user_id", value: String(accountId)),
                  URLQueryItem(name: "message_id", value: String(messageId))
        ]
        if let revision { query.append(URLQueryItem(name: "revision", value: revision)) }
        guard var request = make(origin: origin, token: token, path: "/v1/archive-media", query: query) else { return nil }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    static func make(origin: URL, token: String?, path: String, query: [URLQueryItem]) -> URLRequest? {
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.percentEncodedQuery == nil,
              components.fragment == nil, components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else { return nil }
        if let token {
            guard !token.isEmpty, token.utf8.prefix(513).count <= 512,
                  token.utf8.allSatisfy({ (0x21 ... 0x7e).contains($0) }) else { return nil }
        }
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 65)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }
}
