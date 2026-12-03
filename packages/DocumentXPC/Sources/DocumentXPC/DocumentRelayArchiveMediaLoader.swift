import Darwin
import Foundation

public final class DocumentRelayArchiveMediaFile {
    public let url: URL

    fileprivate init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

final class DocumentRelayArchiveMediaLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let mediaFile: DocumentRelayArchiveMediaFile
    private let expectedSize: Int64
    private let fileDescriptor: Int32
    private let completion: (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void
    private var size: Int64 = 0
    private var accepted = false
    private var failure: DocumentRelayArchiveFailure?
    private var descriptorOpen = true

    static func load(_ request: URLRequest, media: DocumentRelayArchiveMedia, cancellation: DocumentCancellation,
                     completion: @escaping (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void) {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("tg-archive-" + UUID().uuidString).appendingPathExtension(media.fileExtension)
        let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            completion(.failure(.transport))
            return
        }
        let loader = DocumentRelayArchiveMediaLoader(mediaFile: DocumentRelayArchiveMediaFile(url: destination), fileDescriptor: descriptor, expectedSize: media.size, completion: completion)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 1800
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: loader, delegateQueue: queue)
        let task = session.dataTask(with: request)
        cancellation.install { [weak session] in session?.invalidateAndCancel() }
        task.resume()
    }

    private init(mediaFile: DocumentRelayArchiveMediaFile, fileDescriptor: Int32, expectedSize: Int64,
                 completion: @escaping (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void) {
        self.mediaFile = mediaFile
        self.fileDescriptor = fileDescriptor
        self.expectedSize = expectedSize
        self.completion = completion
    }

    deinit {
        if descriptorOpen { _ = close(fileDescriptor) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failure = .invalidResponse
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if failure == nil {
            if let response = response as? HTTPURLResponse {
                switch response.statusCode {
                case 401, 403:
                    failure = .unauthorized
                case 200 where response.mimeType?.lowercased() == "application/octet-stream":
                    if response.expectedContentLength > expectedSize {
                        failure = .responseTooLarge
                    } else if response.expectedContentLength >= 0 && response.expectedContentLength != expectedSize {
                        failure = .invalidResponse
                    } else {
                        accepted = true
                    }
                case 200:
                    failure = .invalidResponse
                default:
                    failure = .serverStatus(response.statusCode)
                }
            } else {
                failure = .invalidResponse
            }
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard accepted, failure == nil else { return }
        guard data.count <= expectedSize - size else {
            failure = .responseTooLarge
            dataTask.cancel()
            return
        }
        let written = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fileDescriptor, base.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written else {
            failure = .transport
            dataTask.cancel()
            return
        }
        size += Int64(data.count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        descriptorOpen = false
        let closed = close(fileDescriptor) == 0
        if let failure {
            completion(.failure(failure))
        } else if error != nil || !closed {
            completion(.failure(.transport))
        } else if accepted && size == expectedSize {
            completion(.success(mediaFile))
        } else {
            completion(.failure(.invalidResponse))
        }
    }
}
