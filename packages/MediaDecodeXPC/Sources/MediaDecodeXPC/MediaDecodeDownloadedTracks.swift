import Foundation
import PlatformServices

public enum MediaDecodeDownloadedTracks {
    public static let maximumFileBytes: Int64 = 200 << 20
    public static let operation = IsolatedOperation(id: IsolatedOperationID(rawValue: 0x10000), maximumRequestBytes: 0, maximumReplyBytes: 1,
                                                   timeLimit: 75, requestAttachments: IsolatedAttachmentCount(files: 3), replyAttachments: .none,
                                                   lane: 0x10000, validateRequest: { $0.data.isEmpty },
                                                   validateReply: { message, _ in message.data == Data([0]) || message.data == Data([1]) })

    public static var isSupported: Bool {
        #if os(macOS) && !LOOM_PORTABLE
        return Platform.current.isolatedService(.mediaDecode).isInstalled
        #else
        return false
        #endif
    }

    @discardableResult
    public static func remux(video: URL, audio: URL, to output: URL, completion: @escaping (Bool) -> Void) -> MediaDecodeRequest {
        let request = MediaDecodeRequest()
        DispatchQueue.global(qos: .userInitiated).async {
            let files = Platform.current.regularFiles
            guard !request.isCancelled else { return }
            guard isSupported, video.isFileURL, audio.isFileURL, output.isFileURL,
                  let videoInput = files.openReadOnly(video.path, maximumBytes: maximumFileBytes),
                  let audioInput = files.openReadOnly(audio.path, maximumBytes: maximumFileBytes),
                  let outgoing = create(output) else {
                if !request.isCancelled { completion(false) }
                return
            }
            let message = IsolatedMessage(Data(), attachments: IsolatedAttachments(files: [videoInput, audioInput, outgoing]))
            let pending = Platform.current.isolatedService(.mediaDecode).submit(operation.id, message: message, timeout: operation.timeLimit, priority: .user) { result in
                request.finish()
                let success = (try? result.get().data) == Data([1]) && (1...maximumFileBytes).contains(PlatformFiles.size(output) ?? 0)
                if !success || request.isCancelled { PlatformFiles.remove(output) }
                if !request.isCancelled { completion(success) }
            }
            request.onCancel { pending.cancel() }
        }
        return request
    }

    private static func create(_ output: URL) -> FileHandle? {
        #if os(macOS) && !LOOM_PORTABLE
        let descriptor = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        return descriptor >= 0 ? FileHandle(fileDescriptor: descriptor, closeOnDealloc: true) : nil
        #else
        return nil
        #endif
    }
}
