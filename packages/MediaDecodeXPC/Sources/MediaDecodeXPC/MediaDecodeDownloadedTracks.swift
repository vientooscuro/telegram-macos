import Darwin
import Foundation

public enum MediaDecodeDownloadedTracks {
    @discardableResult
    public static func remux(video: URL, audio: URL, to output: URL, completion: @escaping (Bool) -> Void) -> MediaDecodeRequest {
        let request = MediaDecodeRequest()
        let attempt = Attempt(request: request, completion: completion)
        request.onCancel { attempt.stop() }
        attempt.start(video: video, audio: audio, output: output)
        return request
    }

    private final class Attempt {
        private let queue = DispatchQueue(label: "org.telegram.MediaDecode.downloaded-tracks")
        private let request: MediaDecodeRequest
        private var completion: ((Bool) -> Void)?
        private var connection: NSXPCConnection?
        private var output: URL?
        private var createdFile = false

        init(request: MediaDecodeRequest, completion: @escaping (Bool) -> Void) {
            self.request = request
            self.completion = completion
        }

        func start(video: URL, audio: URL, output: URL) {
            queue.async { [self] in
                guard self.completion != nil, !self.request.isCancelled,
                      let videoInput = self.readOnlyFile(video), let audioInput = self.readOnlyFile(audio),
                      let board = MediaDecodeLimits.makeBoard(),
                      let serviceName = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices/" + MediaDecodeLimits.bundleName))?.bundleIdentifier else {
                    self.finish(false)
                    return
                }
                let descriptor = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
                guard descriptor >= 0 else {
                    self.finish(false)
                    return
                }
                let outgoing = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                self.output = output
                self.createdFile = true

                let connection = NSXPCConnection(serviceName: serviceName)
                self.connection = connection
                connection.remoteObjectInterface = MediaDecodeLimits.interface()
                connection.invalidationHandler = { [weak self] in self?.stop() }
                connection.interruptionHandler = { [weak self] in self?.stop() }
                connection.resume()
                guard let remote = connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in self?.stop() }) as? MediaDecodeServiceXPC,
                      let remux = remote.remuxDownloadedMP4 else {
                    self.finish(false)
                    return
                }
                remux(videoInput, audioInput, outgoing, board, 0) { [weak self] success in
                    guard let self else { return }
                    self.queue.async {
                        self.finish(success)
                    }
                }
                self.queue.asyncAfter(deadline: .now() + 75) { [weak self] in self?.finish(false) }
            }
        }

        func stop() {
            queue.async { self.finish(false) }
        }

        private func readOnlyFile(_ url: URL) -> FileHandle? {
            let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }

        private func finish(_ success: Bool) {
            guard let completion else { return }
            self.completion = nil
            request.finish()
            connection?.invalidationHandler = nil
            connection?.interruptionHandler = nil
            connection?.invalidate()
            connection = nil
            let deliver = success && !request.isCancelled
            if !deliver && createdFile, let output {
                try? FileManager.default.removeItem(at: output)
            }
            if !request.isCancelled {
                completion(deliver)
            }
        }
    }
}
