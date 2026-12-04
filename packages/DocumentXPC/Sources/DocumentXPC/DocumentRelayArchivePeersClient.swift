import Foundation

enum DocumentRelayArchivePeersRequest {
    static func make(origin: URL, token: String, accountId: Int64, limit: Int, cursor: DocumentRelayArchivePeersCursor?) -> URLRequest? {
        guard accountId > 0, (1...DocumentRelayArchivePeersWire.maximumPeers).contains(limit),
              cursor.map({ $0.isValid && $0.accountId == accountId }) ?? true else { return nil }
        var query = [
            URLQueryItem(name: "tg_user_id", value: String(accountId)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor.token)) }
        return DocumentRelayArchiveRequest.make(origin: origin, token: token, path: "/v1/archive-peers", query: query)
    }
}

public struct ArchivePeersRelayClient {
    private let origin: URL
    private let documentClient: DocumentClient
    private let callbackQueue: DispatchQueue

    public init(origin: URL, documentClient: DocumentClient = .fast, callbackQueue: DispatchQueue = .main) {
        self.origin = origin
        self.documentClient = documentClient
        self.callbackQueue = callbackQueue
    }

    @discardableResult
    public func fetchPage(token: String, accountId: Int64, limit: Int = 100, cursor: DocumentRelayArchivePeersCursor? = nil,
                          completion: @escaping (Result<DocumentRelayArchivePeersPage, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayArchivePeersPage, DocumentRelayArchiveFailure>) -> Void = { result in
            callbackQueue.async {
                if !cancellation.isCancelled { completion(result) }
            }
        }
        guard let request = DocumentRelayArchivePeersRequest.make(origin: origin, token: token, accountId: accountId, limit: limit, cursor: cursor) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }
        DocumentRelayArchiveLoader.load(request, cancellation: cancellation, maximumBytes: DocumentRelayArchivePeersWire.maximumInputBytes) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                deliver(.failure(error))
            case let .success(data):
                let parse = documentClient.parseNativeValue(data: data, kind: .relayArchivePeers, decode: DocumentRelayArchivePeersWire.decode) { page in
                    guard let page, page.matches(limit: limit, previous: cursor?.token) else {
                        deliver(.failure(.invalidResponse))
                        return
                    }
                    deliver(.success(page))
                }
                cancellation.install { parse.cancel() }
            }
        }
        return cancellation
    }
}
