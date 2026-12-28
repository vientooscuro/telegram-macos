import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum DocumentRelayArchiveFailure: Error, Equatable {
    case invalidConfiguration
    case unauthorized
    case serverStatus(Int)
    case invalidResponse
    case responseTooLarge
    case transport
    case restartScan
    case restartScanRetainingRetry
}

public struct DeletedArchiveRelayClient {
    private let origin: URL
    private let documentClient: DocumentClient
    private let callbackQueue: DispatchQueue

    public init(origin: URL, documentClient: DocumentClient = .fast, callbackQueue: DispatchQueue = .main) {
        self.origin = origin
        self.documentClient = documentClient
        self.callbackQueue = callbackQueue
    }

    @discardableResult
    public func fetchMedia(token: String, accountId: Int64, peer: DocumentRelayArchivePeer, messageId: Int32,
                           media: DocumentRelayArchiveMedia,
                           completion: @escaping (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void = { result in
            callbackQueue.async {
                if !cancellation.isCancelled { completion(result) }
            }
        }
        guard media.isValid,
              let request = DocumentRelayArchiveRequest.makeMedia(origin: origin, token: token, accountId: accountId, peer: peer, messageId: messageId, revision: media.revision) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }
        DocumentRelayArchiveMediaLoader.load(request, media: media, cancellation: cancellation, completion: deliver)
        return cancellation
    }

    @discardableResult
    public func fetchPage(token: String, accountId: Int64, peer: DocumentRelayArchivePeer, limit: Int = 200, offset: Int, useKeyset: Bool = false, cursor: DocumentRelayArchiveCursor? = nil, allowShortPages: Bool = false, completion: @escaping (Result<DocumentRelayArchivePage, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayArchivePage, DocumentRelayArchiveFailure>) -> Void = { result in
            callbackQueue.async {
                if !cancellation.isCancelled {
                    completion(result)
                }
            }
        }
        guard let request = DocumentRelayArchiveRequest.make(origin: origin, token: token, accountId: accountId, peer: peer, limit: limit, offset: offset, useKeyset: useKeyset, cursor: cursor, allowShortPages: allowShortPages) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }
        DocumentRelayArchiveLoader.load(request, cancellation: cancellation) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                deliver(.failure(error))
            case let .success(data):
                let parse = documentClient.parseNative(data: data, kind: DocumentNativeKind.relayArchive.rawValue, validate: {
                    DocumentRelayArchiveWire.decode($0) != nil
                }, completion: { reply in
                    guard let page = reply.flatMap(DocumentRelayArchiveWire.decode), page.acceptsCursor(offset: offset, limit: limit, useKeyset: useKeyset, previous: cursor, accountId: accountId, peerId: peer.markedId, allowShortPages: allowShortPages) else {
                        deliver(.failure(.invalidResponse))
                        return
                    }
                    deliver(.success(page))
                })
                cancellation.install { parse.cancel() }
            }
        }
        return cancellation
    }
}

final class DocumentRelayArchiveLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let completion: (Result<Data, DocumentRelayArchiveFailure>) -> Void
    private let maximumBytes: Int
    private let badRequest: ((Data) -> Void)?
    private var data = Data()
    private var isAccepted = false
    private var receivingBadRequest = false
    private var failure: DocumentRelayArchiveFailure?

    static func load(_ request: URLRequest, cancellation: DocumentCancellation,
                     maximumBytes: Int = DocumentRelayArchiveWire.maximumInputBytes, resourceTimeout: TimeInterval = 90,
                     badRequest: ((Data) -> Void)? = nil,
                     completion: @escaping (Result<Data, DocumentRelayArchiveFailure>) -> Void) {
        let loader = DocumentRelayArchiveLoader(maximumBytes: maximumBytes, badRequest: badRequest, completion: completion)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = resourceTimeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: loader, delegateQueue: queue)
        let task = session.dataTask(with: request)
        cancellation.install { [weak session] in session?.invalidateAndCancel() }
        task.resume()
    }

    init(maximumBytes: Int = DocumentRelayArchiveWire.maximumInputBytes, badRequest: ((Data) -> Void)? = nil, completion: @escaping (Result<Data, DocumentRelayArchiveFailure>) -> Void) {
        self.maximumBytes = maximumBytes
        self.badRequest = badRequest
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failure = .invalidResponse
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if failure == nil {
            if let response = response as? HTTPURLResponse {
                switch response.statusCode {
                case 401:
                    failure = .unauthorized
                case 200 where response.mimeType?.lowercased() == "application/json":
                    if response.expectedContentLength > Int64(maximumBytes) {
                        failure = .responseTooLarge
                    } else {
                        isAccepted = true
                    }
                case 200:
                    failure = .invalidResponse
                case 400 where badRequest != nil && response.mimeType?.lowercased() == "application/json":
                    if response.expectedContentLength > Int64(DocumentRelayArchivePeersErrorWire.maximumInputBytes) {
                        failure = .responseTooLarge
                    } else {
                        receivingBadRequest = true
                        isAccepted = true
                    }
                default:
                    failure = .serverStatus(response.statusCode)
                }
            } else {
                failure = .invalidResponse
            }
        }
        completionHandler(isAccepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        let limit = receivingBadRequest ? DocumentRelayArchivePeersErrorWire.maximumInputBytes : maximumBytes
        guard chunk.count <= limit - data.count else {
            failure = .responseTooLarge
            data.removeAll(keepingCapacity: false)
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let failure {
            completion(.failure(failure))
        } else if error != nil {
            completion(.failure(.transport))
        } else if receivingBadRequest, isAccepted, !data.isEmpty, let badRequest {
            badRequest(data)
        } else if receivingBadRequest {
            completion(.failure(.serverStatus(400)))
        } else if isAccepted, !data.isEmpty {
            completion(.success(data))
        } else {
            completion(.failure(.invalidResponse))
        }
        data.removeAll(keepingCapacity: false)
    }
}
