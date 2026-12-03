import Foundation

public struct EditHistoryRelayClient {
    private let origin: URL
    private let documentClient: DocumentClient

    public init(origin: URL, documentClient: DocumentClient = .fast) {
        self.origin = origin
        self.documentClient = documentClient
    }

    @discardableResult
    public func fetchPage(token: String, accountId: Int64, peer: DocumentRelayArchivePeer, messageId: Int32,
                          afterVersion: Int64, completion: @escaping (Result<DocumentRelayEditHistoryPage, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayEditHistoryPage, DocumentRelayArchiveFailure>) -> Void = { result in
            DispatchQueue.main.async {
                if !cancellation.isCancelled {
                    completion(result)
                }
            }
        }
        let limit = DocumentRelayEditHistoryWire.maximumVersions
        guard accountId > 0, let peerId = peer.markedId, messageId > 0, afterVersion >= 0,
              let request = DocumentRelayArchiveRequest.make(origin: origin, token: token, path: "/v1/account-edit-history", query: [
                URLQueryItem(name: "tg_user_id", value: String(accountId)),
                URLQueryItem(name: "peer", value: String(peerId)),
                URLQueryItem(name: "message_id", value: String(messageId)),
                URLQueryItem(name: "after_version", value: String(afterVersion)),
                URLQueryItem(name: "limit", value: String(limit)),
              ]) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }

        DocumentRelayArchiveLoader.load(request, cancellation: cancellation) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                deliver(.failure(error))
            case let .success(data):
                let parse = documentClient.parseNativeValue(data: data, kind: .relayEditHistory,
                                                            decode: DocumentRelayEditHistoryWire.decode) { page in
                    guard let page, page.matches(accountId: accountId, peerId: peerId, messageId: messageId,
                                                  afterVersion: afterVersion, limit: limit) else {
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
