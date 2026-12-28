import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum DocumentRelayArchivePeerRetryRequest {
    static func make(origin: URL, token: String, accountId: Int64, retry: DocumentRelayArchivePeerRetryToken) -> URLRequest? {
        guard retry.isValid, retry.accountId == accountId,
              let request = DocumentRelayArchiveRequest.make(origin: origin, token: token, path: "/v1/archive-peer-retry", query: [
                URLQueryItem(name: "tg_user_id", value: String(accountId)),
                URLQueryItem(name: "retry_token", value: retry.token),
              ]), let url = request.url, url.absoluteString.utf8.count <= 8192 else { return nil }
        return request
    }
}

public struct ArchivePeerRetryRelayClient {
    private let origin: URL
    private let documentClient: DocumentClient
    private let callbackQueue: DispatchQueue

    public init(origin: URL, documentClient: DocumentClient = .fast, callbackQueue: DispatchQueue = .main) {
        self.origin = origin
        self.documentClient = documentClient
        self.callbackQueue = callbackQueue
    }

    static func handleBadRequest(_ data: Data, cancellation: DocumentCancellation,
                                 parse: (Data, @escaping (Bool) -> Void) -> DocumentCancellation,
                                 completion: @escaping (DocumentRelayArchiveFailure) -> Void) {
        guard !cancellation.isCancelled else { return }
        guard !data.isEmpty, data.count <= DocumentRelayArchivePeerRetryWire.maximumInputBytes else {
            completion(.serverStatus(400))
            return
        }
        let operation = parse(data) { restart in
            guard !cancellation.isCancelled else { return }
            completion(restart ? .restartScanRetainingRetry : .serverStatus(400))
        }
        cancellation.install { operation.cancel() }
    }

    @discardableResult
    public func retry(token: String, accountId: Int64, retry: DocumentRelayArchivePeerRetryToken,
                      completion: @escaping (Result<DocumentRelayArchivePeerRetryResult, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayArchivePeerRetryResult, DocumentRelayArchiveFailure>) -> Void = { result in
            callbackQueue.async {
                if !cancellation.isCancelled { completion(result) }
            }
        }
        guard let request = DocumentRelayArchivePeerRetryRequest.make(origin: origin, token: token, accountId: accountId, retry: retry) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }
        DocumentRelayArchiveLoader.load(request, cancellation: cancellation, maximumBytes: DocumentRelayArchivePeerRetryWire.maximumInputBytes, badRequest: { data in
            Self.handleBadRequest(data, cancellation: cancellation, parse: { data, completion in
                documentClient.parseNative(data: data, kind: DocumentNativeKind.relayArchivePeerRetryError.rawValue, validate: DocumentRelayArchivePeerRetryWire.isRetainRestart) { reply in
                    completion(reply.map(DocumentRelayArchivePeerRetryWire.isRetainRestart) ?? false)
                }
            }, completion: { deliver(.failure($0)) })
        }) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                deliver(.failure(error))
            case let .success(data):
                let parse = documentClient.parseNative(data: data, kind: .relayArchivePeerRetry, decode: DocumentRelayArchivePeerRetryWire.decode) { value in
                    guard let value else { deliver(.failure(.invalidResponse)); return }
                    deliver(.success(value))
                }
                cancellation.install { parse.cancel() }
            }
        }
        return cancellation
    }
}
