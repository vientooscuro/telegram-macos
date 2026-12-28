import DocumentXPC
import Foundation
import ImageDecodeXPC
import LottiePlayer
import MediaDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramCore

enum RemoteDeletedArchiveMedia {
    struct Dimensions {
        let width: Int32?
        let height: Int32?
        let duration: Double?
    }

    private static let queue = Queue(name: "Telegram.RemoteDeletedArchiveMedia", qos: .utility)

    static func resource(for messageId: Int32, account: Account, peerId: PeerId, size: Int64, identitySuffix: String = "") -> LocalFileMediaResource {
        let key = "relay-archive-\(account.id.int64)-\(account.peerId.toInt64())-\(peerId.toInt64())-\(messageId)" + identitySuffix
        return LocalFileMediaResource(fileId: LocalDeletedArchiveMedia.stableId(key), size: size)
    }

    static func contains(_ id: MediaResourceId, in message: Message) -> Bool {
        return message.media.contains { media in
            if let file = media as? TelegramMediaFile {
                return file.resource.id == id
            }
            if let image = media as? TelegramMediaImage {
                return image.representations.contains { $0.resource.id == id }
            }
            return false
        }
    }

    static func isStored(_ resource: LocalFileMediaResource, in account: Account) -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let path = account.postbox.mediaBox.completedResourceStoragePath(id: resource.id)
            let complete = path.flatMap { MediaBoxContent.contentSize(path: $0) } == resource.size
            subscriber.putNext(complete)
            subscriber.putCompletion()
            return EmptyDisposable
        } |> runOn(queue)
    }

    static func prepare(file: DocumentRelayArchiveMediaFile, descriptor: DocumentRelayArchiveMedia, resource: LocalFileMediaResource,
                        account: Account, isAllowed: @escaping () -> Bool) -> Signal<Media?, NoError> {
        return (inspect(file, descriptor: descriptor)
        |> mapToSignal { measured -> Signal<Media?, NoError> in
            guard let measured else { return .single(nil) }
            return Signal { subscriber in
                let mediaBox = account.postbox.mediaBox
                guard isAllowed(), !mediaBox.encryption.encryptsWrites || mediaBox.encryption.writeCipher() != nil else {
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    return EmptyDisposable
                }
                let copied = mediaBox.copyResourceData(resource.id, fromTempPath: file.url.path, synchronous: true)
                if copied, isAllowed() {
                    subscriber.putNext(build(descriptor, resource: resource, dimensions: measured))
                } else {
                    subscriber.putNext(nil)
                }
                subscriber.putCompletion()
                return EmptyDisposable
            } |> runOn(queue)
        })
    }

    static func build(_ descriptor: DocumentRelayArchiveMedia, resource: LocalFileMediaResource, dimensions: Dimensions? = nil) -> Media {
        let documentFallback = requiresDocumentFallback(descriptor)
        return LocalDeletedArchiveMedia.build(kind: documentFallback ? .document : descriptor.kind,
            mime: documentFallback ? "application/octet-stream" : descriptor.mimeType,
            width: dimensions?.width ?? descriptor.width, height: dimensions?.height ?? descriptor.height,
            duration: dimensions?.duration ?? descriptor.duration, emoji: descriptor.emoji,
            fileName: "attachment." + descriptor.fileExtension, identifier: resource.fileId, resource: resource, size: descriptor.size)
    }

    private static func requiresDocumentFallback(_ descriptor: DocumentRelayArchiveMedia) -> Bool {
        switch descriptor.kind {
        case .photo, .sticker:
            return descriptor.size > 64 * 1024 * 1024
        case .gif where descriptor.mimeType.lowercased() == "image/gif":
            return descriptor.size > 64 * 1024 * 1024
        case .animatedSticker:
            return descriptor.size > 8 * 1024 * 1024
        default:
            return false
        }
    }

    private static func inspect(_ file: DocumentRelayArchiveMediaFile, descriptor: DocumentRelayArchiveMedia) -> Signal<Dimensions?, NoError> {
        if requiresDocumentFallback(descriptor) {
            return .single(Dimensions(width: nil, height: nil, duration: nil))
        }
        switch descriptor.kind {
        case .document:
            return .single(Dimensions(width: nil, height: nil, duration: nil))
        case .photo, .sticker:
            return inspectImage(file)
        case .gif where descriptor.mimeType.lowercased() == "image/gif":
            return inspectImage(file)
        case .animatedSticker:
            return Signal { subscriber in
                let data = try? Data(contentsOf: file.url, options: .mappedIfSafe)
                let renderer = data.flatMap { LottieRemoteHooks.makeRenderer($0) }
                subscriber.putNext(renderer.map { _ in Dimensions(width: nil, height: nil, duration: nil) })
                subscriber.putCompletion()
                return EmptyDisposable
            } |> runOn(queue)
        case .video, .videoMessage, .videoSticker, .gif, .voice, .audio:
            let audio = descriptor.kind == .voice || descriptor.kind == .audio
            return Signal { subscriber in
                MediaDecodeClient.shared.metadata(path: file.url.path) { result in
                    guard let info = try? result.get(), audio ? info.hasAudio : info.hasVideo else {
                        subscriber.putNext(nil)
                        subscriber.putCompletion()
                        return
                    }
                    let duration = audio && info.audioDuration > 0 ? info.audioDuration : info.duration
                    let measured = Dimensions(width: pixelCount(CGFloat(info.width)), height: pixelCount(CGFloat(info.height)),
                                              duration: duration.isFinite && duration > 0 ? duration : nil)
                    subscriber.putNext(measured)
                    subscriber.putCompletion()
                }
                return EmptyDisposable
            }
        }
    }

    private static func inspectImage(_ file: DocumentRelayArchiveMediaFile) -> Signal<Dimensions?, NoError> {
        return Signal { subscriber in
            guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe) else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let request = ImageDecodeClient.shared.decodeWithRetry(data, options: ImageDecodeOptions(probeOnly: true)) { result in
                let measured = result.flatMap { image -> Dimensions? in
                    let size = image.orientation >= 5
                        ? CGSize(width: image.originalSize.height, height: image.originalSize.width)
                        : image.originalSize
                    guard let width = pixelCount(size.width), let height = pixelCount(size.height) else { return nil }
                    return Dimensions(width: width, height: height, duration: nil)
                }
                subscriber.putNext(measured)
                subscriber.putCompletion()
            }
            return ActionDisposable { request.cancel() }
        } |> runOn(queue)
    }

    private static func pixelCount(_ value: CGFloat) -> Int32? {
        guard value.isFinite, (1...32768).contains(value) else { return nil }
        return Int32(value)
    }
}
