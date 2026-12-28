import Foundation
import DocumentXPC
import ImageDecodeXPC
import InAppSettings
import ChatInputText
import MediaDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramLinks
import TelegramUtils
import PlatformServices

enum ChatOutgoingSocialMediaResult {
    case original
    case ready(ChatDownloadedSocialMedia)
}

final class ChatDownloadedSocialMedia {
    private let files: SocialMediaDownloadJob.Media
    private let transferred = Atomic(value: false)
    let attachments: [Media]

    init(files: SocialMediaDownloadJob.Media, attachments: [Media]) {
        self.files = files
        self.attachments = attachments
    }

    func keepEnqueuedFiles() {
        _ = transferred.swap(true)
    }

    deinit {
        if !transferred.with({ $0 }) {
            files.discard()
        }
    }
}

enum ChatOutgoingSocialMedia {
    private static let preparation = DispatchQueue(label: "org.telegram.social-media-download.prepare", qos: .userInitiated)

    static func enabledLink(_ text: String) -> OutgoingSocialMediaLink? {
        guard let link = OutgoingSocialMediaLink(text) else { return nil }
        let enabled: Bool
        switch link {
        case .tiktok:
            enabled = ForkMediaPreference.downloadTikTok.isEnabled
        case .youtubeShort:
            enabled = ForkMediaPreference.downloadYouTubeShorts.isEnabled
        case .instagramVideo:
            enabled = ForkMediaPreference.downloadInstagramReels.isEnabled
        }
        return enabled ? link : nil
    }

    static func hasMediaPermissions(_ link: OutgoingSocialMediaLink, peer: Peer) -> Bool {
        let rights: [TelegramChatBannedRightsFlags]
        switch link {
        case .tiktok:
            rights = [.banSendVideos, .banSendPhotos]
        case .youtubeShort, .instagramVideo:
            rights = [.banSendVideos]
        }
        for right in rights {
            if let channel = peer as? TelegramChannel, channel.hasBannedPermission(right) != nil {
                return false
            }
            if let group = peer as? TelegramGroup, group.hasBannedPermission(right) {
                return false
            }
        }
        return true
    }

    static func download(_ link: OutgoingSocialMediaLink, context: any AccountContextProtocol, slowMode: Bool) -> Signal<ChatOutgoingSocialMediaResult, NoError> {
        return Signal { subscriber in
            let cancelled = Atomic(value: false)
            let job = SocialMediaDownloadJob(link: link, hasSlowMode: slowMode, resolve: { input, completion in
                let request = DocumentClient.shared.resolveSocialMedia(input, completion: completion)
                return { request.cancel() }
            }, combineTracks: MediaDecodeDownloadedTracks.isSupported ? { video, audio, output, completion in
                let request = MediaDecodeDownloadedTracks.remux(video: video, audio: audio, to: output, completion: completion)
                return { request.cancel() }
            } : nil)
            job.start(progress: { _, _ in }, completion: { result in
                guard !cancelled.with({ $0 }) else {
                    (try? result.get())?.discard()
                    return
                }
                switch result {
                case let .success(files):
                    prepare(files, link: link, context: context, cancelled: cancelled) { attachments in
                        guard !cancelled.with({ $0 }) else { files.discard(); return }
                        if let attachments {
                            subscriber.putNext(.ready(ChatDownloadedSocialMedia(files: files, attachments: attachments)))
                        } else {
                            files.discard()
                            subscriber.putNext(.original)
                        }
                        subscriber.putCompletion()
                    }
                case .failure(.cancelled):
                    subscriber.putCompletion()
                case .failure:
                    subscriber.putNext(.original)
                    subscriber.putCompletion()
                }
            })
            return ActionDisposable {
                _ = cancelled.swap(true)
                job.cancel()
            }
        } |> deliverOnMainQueue
    }

    static func enqueue(_ downloaded: ChatDownloadedSocialMedia, from link: OutgoingSocialMediaLink, includeSource: Bool, context: any AccountContextProtocol, destination: PeerId, reply: EngineMessageReplySubject?, thread: Int64?, replyStory: StoryId?, silent: Bool, date: Date?, repeatPeriod: Int32?, sendAs: PeerId?, effect: AvailableMessageEffects.MessageEffect?) -> Signal<[MessageId?], NoError> {
        var common: [MessageAttribute] = []
        if silent || FastSettings.isChannelMessagesMuted(destination) {
            common.append(NotificationInfoMessageAttribute(flags: [.muted]))
        }
        if let date {
            common.append(OutgoingScheduleInfoMessageAttribute(scheduleTime: Int32(date.timeIntervalSince1970), repeatPeriod: repeatPeriod))
        }
        if let sendAs {
            common.append(SendAsMessageAttribute(peerId: sendAs))
        }
        let caption = caption(link, includeSource: includeSource)
        var group: Int64?
        let attachments = downloaded.attachments
        let outgoing: [EnqueueMessage] = attachments.enumerated().map { index, media in
            if attachments.count > 1, index % 10 == 0, attachments.count - index > 1 {
                group = randomID()
            } else if index % 10 == 0 {
                group = nil
            }
            var attributes = common
            if index == 0 {
                if let effect { attributes.append(EffectMessageAttribute(id: effect.id)) }
                attributes.append(TextEntitiesMessageAttribute(entities: caption.messageTextEntities([], extractDates: false)))
            }
            return .message(text: index == 0 ? caption.inputText : "", attributes: attributes, inlineStickers: [:], mediaReference: .standalone(media: media), threadId: thread, replyToMessageId: reply, replyToStoryId: replyStory, localGroupingKey: group, correlationId: nil, bubbleUpEmojiOrStickersets: [])
        }
        return enqueueMessages(account: context.account, peerId: destination, messages: outgoing)
            |> take(1)
            |> afterNext { ids in
                if ids.contains(where: { $0 != nil }) { downloaded.keepEnqueuedFiles() }
            }
    }

    private static func caption(_ link: OutgoingSocialMediaLink, includeSource: Bool) -> ChatTextInputState {
        guard includeSource else { return ChatTextInputState() }
        let service: String
        switch link {
        case .tiktok: service = "TikTok"
        case .youtubeShort: service = "YouTube"
        case .instagramVideo: service = "Instagram"
        }
        let text = L.linkDownload.caption(service)
        let range = (text as NSString).range(of: service)
        guard range.location != NSNotFound else { return ChatTextInputState(inputText: text) }
        let urlRange = range.location..<(range.location + range.length)
        let end = text.utf16.count
        return ChatTextInputState(inputText: text, selectionRange: end..<end, attributes: [.url(urlRange, link.sourceURL.absoluteString)])
    }

    private static func prepare(_ files: SocialMediaDownloadJob.Media, link: OutgoingSocialMediaLink, context: any AccountContextProtocol, cancelled: Atomic<Bool>, completion: @escaping ([Media]?) -> Void) {
        switch files.kind {
        case .video:
            guard let file = files.files.first else { completion(nil); return }
            MediaDecodeClient.shared.metadata(path: file.path) { result in
                guard !cancelled.with({ $0 }), let metadata = try? result.get(),
                      metadata.hasVideo, (1...16384).contains(metadata.displaySize.width),
                      (1...16384).contains(metadata.displaySize.height), metadata.duration > 0,
                      let size = fileSize(file),
                      (1...DocumentSocialMediaRequest.maximumFileBytes).contains(size) else { completion(nil); return }
                if case .youtubeShort = link, metadata.duration > 180 {
                    completion(nil)
                    return
                }
                preparation.async {
                    guard !cancelled.with({ $0 }) else { completion(nil); return }
                    let image = MediaDecodeFiles.current.firstFrame(path: file.path, maximumSize: CGSize(width: 320, height: 320))
                    guard !cancelled.with({ $0 }) else { completion(nil); return }
                    let preview = image.flatMap { thumbnail($0, context: context) }
                    let resource = LocalFileReferenceMediaResource(localFilePath: file.path, randomId: randomID(), isUniquelyReferencedTemporaryFile: true, size: size)
                    let dimensions = PixelDimensions(width: Int32(metadata.width), height: Int32(metadata.height))
                    let attributes: [TelegramMediaFileAttribute] = [.FileName(fileName: file.lastPathComponent), .Video(duration: metadata.duration, size: dimensions, flags: [.supportsStreaming], preloadSize: nil, coverTime: nil, videoCodec: nil)]
                    let media = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: randomID()), partialReference: nil, resource: resource, previewRepresentations: [preview].compactMap { $0 }, videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: size, attributes: attributes, alternativeRepresentations: [])
                    completion([media])
                }
            }
        case .photos:
            preparation.async {
                var media: [Media] = []
                for file in files.files {
                    guard !cancelled.with({ $0 }), let item = photo(file) else { completion(nil); return }
                    media.append(item)
                }
                completion(media.isEmpty ? nil : media)
            }
        }
    }

    private static func photo(_ file: URL) -> TelegramMediaImage? {
        guard let raw = try? Data(contentsOf: file, options: .mappedIfSafe),
              let image = isolatedImportCGImage(data: raw, maxPixelSize: 2560) else { return nil }
        let destination = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".jpg")
        guard let data = compressImageToJPEG(image, quality: 0.87),
              (try? data.write(to: destination)) != nil else { return nil }
        try? FileManager.default.removeItem(at: file)
        let id = randomID()
        let resource = LocalFileReferenceMediaResource(localFilePath: destination.path, randomId: id, isUniquelyReferencedTemporaryFile: true, size: Int64(data.count))
        let dimensions = PixelDimensions(width: Int32(image.width), height: Int32(image.height))
        let representation = TelegramMediaImageRepresentation(dimensions: dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: nil)
        return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: id), representations: [representation], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
    }

    private static func thumbnail(_ image: PlatformImage, context: any AccountContextProtocol) -> TelegramMediaImageRepresentation? {
        guard let data = Platform.current.jpegData(image.storage.identity, quality: 0.7) else { return nil }
        let resource = LocalFileMediaResource(fileId: randomID(), size: Int64(data.count))
        context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
        let dimensions = PixelDimensions(width: Int32(image.width), height: Int32(image.height))
        return TelegramMediaImageRepresentation(dimensions: dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: nil)
    }

    private static func fileSize(_ path: URL) -> Int64? {
        return (try? path.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    private static func randomID() -> Int64 {
        return Int64.random(in: Int64.min...Int64.max)
    }
}
