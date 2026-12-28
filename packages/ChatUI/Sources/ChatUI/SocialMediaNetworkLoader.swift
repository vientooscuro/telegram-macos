import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import DocumentXPC

final class SocialMediaNetworkLoader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Failure: Error, Equatable {
        case rejectedAddress
        case restricted(Int)
        case status(Int)
        case tooLarge
        case transfer
        case cancelled
    }

    struct Response {
        let file: URL
        let finalURL: URL
        let size: Int64
    }

    private struct Pending {
        let hosts: [String]
        let destination: URL
        let limit: Int64
        let progress: (Int64, Int64?) -> Void
        let completion: (Result<Response, Failure>) -> Void
        var result: Result<Response, Failure>?
    }

    private let queue = DispatchQueue(label: "org.telegram.social-media-download.network")
    private var pending: [Int: Pending] = [:]
    private var closed = false
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 600
        configuration.urlCredentialStorage = nil
        configuration.httpCookieAcceptPolicy = .always
        let delegate = OperationQueue()
        delegate.maxConcurrentOperationCount = 1
        delegate.underlyingQueue = queue
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegate)
    }()

    func load(_ request: URLRequest, to destination: URL, allowedHosts: [String], maximumBytes: Int64, progress: @escaping (Int64, Int64?) -> Void = { _, _ in }, completion: @escaping (Result<Response, Failure>) -> Void) {
        queue.async {
            guard !self.closed else {
                completion(.failure(.cancelled))
                return
            }
            guard maximumBytes > 0, maximumBytes <= DocumentSocialMediaRequest.maximumFileBytes,
                  let url = request.url, DocumentSocialMediaRequest.permits(url, domains: allowedHosts) else {
                completion(.failure(.rejectedAddress))
                return
            }
            let task = self.session.downloadTask(with: request)
            self.pending[task.taskIdentifier] = Pending(hosts: allowedHosts, destination: destination, limit: maximumBytes, progress: progress, completion: completion)
            task.resume()
        }
    }

    func finish() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            let requests = self.pending
            self.pending = [:]
            self.session.invalidateAndCancel()
            for request in requests.values {
                if case let .success(result) = request.result {
                    try? FileManager.default.removeItem(at: result.file)
                }
                request.completion(.failure(.cancelled))
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard var operation = pending[task.taskIdentifier] else { completionHandler(nil); return }
        guard let url = request.url, DocumentSocialMediaRequest.permits(url, domains: operation.hosts) else {
            operation.result = .failure(.rejectedAddress)
            pending[task.taskIdentifier] = operation
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        guard var operation = pending[id], operation.result == nil else { return }
        if totalBytesWritten < 0 || totalBytesWritten > operation.limit || totalBytesExpectedToWrite > operation.limit {
            operation.result = .failure(.tooLarge)
            pending[id] = operation
            downloadTask.cancel()
        } else {
            operation.progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        guard var operation = pending[id], operation.result == nil else { return }
        operation.result = makeResult(task: downloadTask, location: location, operation: operation)
        pending[id] = operation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let operation = pending.removeValue(forKey: task.taskIdentifier) else { return }
        if let result = operation.result {
            if error == nil {
                operation.completion(result)
            } else if case let .success(output) = result {
                try? FileManager.default.removeItem(at: output.file)
                operation.completion(.failure(.transfer))
            } else {
                operation.completion(result)
            }
        } else {
            operation.completion(.failure(.transfer))
        }
    }

    private func makeResult(task: URLSessionDownloadTask, location: URL, operation: Pending) -> Result<Response, Failure> {
        guard let response = task.response as? HTTPURLResponse,
              let finalURL = response.url, DocumentSocialMediaRequest.permits(finalURL, domains: operation.hosts) else {
            return .failure(.rejectedAddress)
        }
        switch response.statusCode {
        case 401, 403, 429:
            return .failure(.restricted(response.statusCode))
        case 200...299:
            break
        default:
            return .failure(.status(response.statusCode))
        }
        do {
            let values = try location.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { return .failure(.transfer) }
            guard Int64(size) <= operation.limit else { return .failure(.tooLarge) }
            try FileManager.default.moveItem(at: location, to: operation.destination)
            return .success(Response(file: operation.destination, finalURL: finalURL, size: Int64(size)))
        } catch {
            return .failure(.transfer)
        }
    }
}
