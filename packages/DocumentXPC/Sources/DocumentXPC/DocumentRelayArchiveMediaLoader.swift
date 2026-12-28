import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
    private let file: FileHandle
    private let completion: (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void
    private var size: Int64 = 0
    private var accepted = false
    private var failure: DocumentRelayArchiveFailure?

    static func load(_ request: URLRequest, media: DocumentRelayArchiveMedia, cancellation: DocumentCancellation,
                     completion: @escaping (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void) {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("tg-archive-" + UUID().uuidString).appendingPathExtension(media.fileExtension)
        guard let file = create(destination) else {
            completion(.failure(.transport))
            return
        }
        let loader = DocumentRelayArchiveMediaLoader(mediaFile: DocumentRelayArchiveMediaFile(url: destination), file: file, expectedSize: media.size, completion: completion)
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

    private init(mediaFile: DocumentRelayArchiveMediaFile, file: FileHandle, expectedSize: Int64,
                 completion: @escaping (Result<DocumentRelayArchiveMediaFile, DocumentRelayArchiveFailure>) -> Void) {
        self.mediaFile = mediaFile
        self.file = file
        self.expectedSize = expectedSize
        self.completion = completion
    }

    private static func create(_ destination: URL) -> FileHandle? {
        #if os(Windows)
        do {
            try Data().write(to: destination, options: .withoutOverwriting)
            return try FileHandle(forWritingTo: destination)
        } catch { return nil }
        #else
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        return fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
        #endif
    }

    private func append(_ data: Data) -> Bool {
        if #available(macOS 10.15.4, *) { return (try? file.write(contentsOf: data)) != nil }
        #if !os(Windows)
        var remaining = data[...]
        while !remaining.isEmpty {
            let chunk = Array(remaining.prefix(65536))
            let count = write(file.fileDescriptor, chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return false }
            remaining = remaining.dropFirst(count)
        }
        #endif
        return true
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
        guard append(data) else {
            failure = .transport
            dataTask.cancel()
            return
        }
        size += Int64(data.count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        let closed: Bool
        if #available(macOS 10.15, *) {
            closed = (try? file.close()) != nil
        } else {
            file.closeFile()
            closed = true
        }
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
