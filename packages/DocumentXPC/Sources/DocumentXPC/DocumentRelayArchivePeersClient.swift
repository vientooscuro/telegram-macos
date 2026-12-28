import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum DocumentRelayArchivePeersRequest {
    static func make(origin: URL, token: String, accountId: Int64, limit: Int, cursor: DocumentRelayArchivePeersCursor?, deferred: DocumentRelayArchivePeersDeferredOptions? = nil) -> URLRequest? {
        guard accountId > 0, (1...DocumentRelayArchivePeersWire.maximumPeers).contains(limit),
              cursor.map({ $0.isValid && $0.accountId == accountId }) ?? true,
              deferred.map({ $0.isValid(accountId: accountId) }) ?? true else { return nil }
        var query = [
            URLQueryItem(name: "tg_user_id", value: String(accountId)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor.token)) }
        if let deferred {
            query.append(URLQueryItem(name: "defer", value: "1"))
            query.append(URLQueryItem(name: "retry_capacity", value: String(deferred.capacity)))
            query.append(contentsOf: deferred.knownRetry.map { URLQueryItem(name: "known_retry", value: $0.token) })
        }
        guard let request = DocumentRelayArchiveRequest.make(origin: origin, token: token, path: "/v1/archive-peers", query: query),
              let url = request.url, url.absoluteString.utf8.count <= 8192 else { return nil }
        return request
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

    static func handleBadRequest(_ data: Data, hasCursor: Bool, cancellation: DocumentCancellation,
                                 parse: (Data, @escaping (Bool) -> Void) -> DocumentCancellation,
                                 completion: @escaping (DocumentRelayArchiveFailure) -> Void) {
        guard !cancellation.isCancelled else { return }
        guard hasCursor, !data.isEmpty, data.count <= DocumentRelayArchivePeersErrorWire.maximumInputBytes else {
            completion(.serverStatus(400))
            return
        }
        let operation = parse(data) { restart in
            guard !cancellation.isCancelled else { return }
            completion(restart ? .restartScan : .serverStatus(400))
        }
        cancellation.install { operation.cancel() }
    }

    static func handleV2BadRequest(_ data: Data, hasCursor: Bool, hasKnownRetry: Bool, cancellation: DocumentCancellation,
                                   parse: (Data, @escaping (DocumentRelayArchiveFailure?) -> Void) -> DocumentCancellation,
                                   completion: @escaping (DocumentRelayArchiveFailure) -> Void) {
        guard !cancellation.isCancelled else { return }
        guard (hasCursor || hasKnownRetry), !data.isEmpty, data.count <= DocumentRelayArchivePeersErrorWire.maximumInputBytes else {
            completion(.serverStatus(400))
            return
        }
        let operation = parse(data) { failure in
            guard !cancellation.isCancelled else { return }
            switch failure {
            case .restartScan where hasCursor:
                completion(hasKnownRetry ? .restartScanRetainingRetry : .restartScan)
            case .restartScanRetainingRetry where hasKnownRetry:
                completion(.restartScanRetainingRetry)
            default:
                completion(.serverStatus(400))
            }
        }
        cancellation.install { operation.cancel() }
    }

    @discardableResult
    public func fetchPage(token: String, accountId: Int64, limit: Int = 100, cursor: DocumentRelayArchivePeersCursor? = nil,
                          deferred: DocumentRelayArchivePeersDeferredOptions? = nil,
                          completion: @escaping (Result<DocumentRelayArchivePeersPage, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayArchivePeersPage, DocumentRelayArchiveFailure>) -> Void = { result in
            callbackQueue.async {
                if !cancellation.isCancelled { completion(result) }
            }
        }
        guard let request = DocumentRelayArchivePeersRequest.make(origin: origin, token: token, accountId: accountId, limit: limit, cursor: cursor, deferred: deferred) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }
        DocumentRelayArchiveLoader.load(request, cancellation: cancellation, maximumBytes: DocumentRelayArchivePeersWire.maximumInputBytes, badRequest: { data in
            if let deferred {
                Self.handleV2BadRequest(data, hasCursor: cursor != nil, hasKnownRetry: !deferred.knownRetry.isEmpty, cancellation: cancellation, parse: { data, completion in
                    documentClient.parseNative(data: data, kind: DocumentNativeKind.relayArchivePeersError.rawValue, validate: {
                        DocumentRelayArchivePeersErrorWire.isRestart($0) || DocumentRelayArchivePeerRetryWire.isRetainRestart($0)
                    }) { reply in
                        if let reply, DocumentRelayArchivePeersErrorWire.isRestart(reply) { completion(.restartScan) }
                        else if let reply, DocumentRelayArchivePeerRetryWire.isRetainRestart(reply) { completion(.restartScanRetainingRetry) }
                        else { completion(nil) }
                    }
                }, completion: { deliver(.failure($0)) })
            } else {
                Self.handleBadRequest(data, hasCursor: cursor != nil, cancellation: cancellation, parse: { data, completion in
                    documentClient.parseNative(data: data, kind: DocumentNativeKind.relayArchivePeersError.rawValue, validate: DocumentRelayArchivePeersErrorWire.isRestart) { reply in
                        completion(reply.map(DocumentRelayArchivePeersErrorWire.isRestart) ?? false)
                    }
                }, completion: { deliver(.failure($0)) })
            }
        }) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                deliver(.failure(error))
            case let .success(data):
                let parse = documentClient.parseNative(data: data, kind: .relayArchivePeers, decode: DocumentRelayArchivePeersWire.decode) { page in
                    guard let page, page.matches(limit: limit, previous: cursor?.token, deferred: deferred) else {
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
