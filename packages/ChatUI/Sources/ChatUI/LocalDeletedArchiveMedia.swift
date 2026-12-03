import DocumentXPC
import Foundation
import Postbox
import TelegramCore

enum LocalDeletedArchiveMedia {
    static func rebuild(record: MessageSavingRecord) -> Media? {
        guard let path = record.mediaPath else {
            return nil
        }
        guard let size = fileSize(at: path) else {
            return nil
        }

        let identifier = stableId(record.id)
        let resource = LocalFileReferenceMediaResource(
            localFilePath: path,
            randomId: identifier,
            isUniquelyReferencedTemporaryFile: false,
            size: size
        )
        let displayName = (record.text.hasPrefix("[") && record.text.hasSuffix("]"))
            ? String(record.text.dropFirst().dropLast()) : (path as NSString).lastPathComponent
        let kind = record.mediaKind.flatMap { DocumentRelayArchiveMediaKind(rawValue: $0.rawValue) } ?? .document
        return build(kind: kind, mime: record.mediaMimeType, width: record.mediaWidth, height: record.mediaHeight,
                     duration: record.mediaDuration, emoji: record.mediaEmoji, fileName: displayName,
                     identifier: identifier, resource: resource, size: size)
    }

    static func build(kind: DocumentRelayArchiveMediaKind, mime: String?, width: Int32?, height: Int32?, duration: Double?,
                      emoji: String?, fileName: String, identifier: Int64, resource: TelegramMediaResource, size: Int64) -> Media {
        let dimensions = PixelDimensions(width: width ?? defaultDimension(for: kind), height: height ?? defaultDimension(for: kind))
        if case .photo = kind {
            return TelegramMediaImage(
                imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: identifier),
                representations: [TelegramMediaImageRepresentation(
                    dimensions: dimensions,
                    resource: resource,
                    progressiveSizes: [],
                    immediateThumbnailData: nil
                )],
                immediateThumbnailData: nil,
                reference: nil,
                partialReference: nil,
                flags: []
            )
        }

        let seconds = duration ?? 0
        var attributes: [TelegramMediaFileAttribute] = []
        var mimeType = mime ?? ""
        switch kind {
        case .photo:
            break
        case .sticker:
            attributes = [
                .Sticker(displayText: emoji ?? "", packReference: nil, maskData: nil),
                .ImageSize(size: dimensions)
            ]
            if mimeType.isEmpty {
                mimeType = "image/webp"
            }
        case .animatedSticker:
            attributes = [
                .Sticker(displayText: emoji ?? "", packReference: nil, maskData: nil),
                .ImageSize(size: dimensions),
                .FileName(fileName: "sticker.tgs"),
                .Animated
            ]
            mimeType = "application/x-tgsticker"
        case .videoSticker:
            attributes = [
                .Sticker(displayText: emoji ?? "", packReference: nil, maskData: nil),
                .ImageSize(size: dimensions),
                .FileName(fileName: "sticker.webm")
            ]
            mimeType = "video/webm"
        case .gif:
            attributes = [
                .Animated,
                .Video(duration: seconds, size: dimensions, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil),
                .FileName(fileName: "animation.mp4")
            ]
            if mimeType.isEmpty {
                mimeType = "video/mp4"
            }
        case .video:
            attributes = [
                .Video(duration: seconds, size: dimensions, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil),
                .FileName(fileName: "video.mp4")
            ]
            if mimeType.isEmpty {
                mimeType = "video/mp4"
            }
        case .videoMessage:
            attributes = [
                .Video(duration: seconds, size: dimensions, flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil),
                .FileName(fileName: "video.mp4")
            ]
            if mimeType.isEmpty {
                mimeType = "video/mp4"
            }
        case .audio, .voice:
            let audioDuration = Int(min(max(0, seconds), Double(Int32.max)))
            attributes = [
                .Audio(isVoice: kind == .voice, duration: audioDuration, title: nil, performer: nil, waveform: nil),
                .FileName(fileName: fileName)
            ]
        case .document:
            attributes = [.FileName(fileName: fileName)]
            if mimeType.isEmpty {
                mimeType = "application/octet-stream"
            }
        }

        return TelegramMediaFile(
            fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: identifier),
            partialReference: nil,
            resource: resource,
            previewRepresentations: [],
            videoThumbnails: [],
            immediateThumbnailData: nil,
            mimeType: mimeType,
            size: size,
            attributes: attributes,
            alternativeRepresentations: []
        )
    }

    static func isPlaceholderText(_ text: String, for kind: MessageSavingMediaKind) -> Bool {
        guard let kind = DocumentRelayArchiveMediaKind(rawValue: kind.rawValue) else { return false }
        return isPlaceholderText(text, for: kind)
    }

    static func isPlaceholderText(_ text: String, for kind: DocumentRelayArchiveMediaKind) -> Bool {
        switch kind {
        case .photo:
            return text == "[Photo]"
        case .sticker, .animatedSticker, .videoSticker:
            return text == "[Sticker]"
        case .gif:
            return text == "[GIF]"
        case .video:
            return text == "[Video]"
        case .videoMessage:
            return text == "[Video message]"
        case .audio, .voice, .document:
            return false
        }
    }

    private static func defaultDimension(for kind: DocumentRelayArchiveMediaKind) -> Int32 {
        switch kind {
        case .sticker, .animatedSticker, .videoSticker:
            return 512
        default:
            return 1280
        }
    }

    private static func fileSize(at path: String) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let value = attributes[.size] as? NSNumber else {
            return nil
        }
        return value.int64Value
    }

    static func stableId(_ string: String) -> Int64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int64(bitPattern: hash & 0x7fffffffffffffff)
    }
}
