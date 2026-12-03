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
        guard let kind = record.mediaKind else {
            let displayName = (record.text.hasPrefix("[") && record.text.hasSuffix("]"))
                ? String(record.text.dropFirst().dropLast()) : (path as NSString).lastPathComponent
            return TelegramMediaFile(
                fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: identifier),
                partialReference: nil,
                resource: resource,
                previewRepresentations: [],
                videoThumbnails: [],
                immediateThumbnailData: nil,
                mimeType: record.mediaMimeType ?? "application/octet-stream",
                size: size,
                attributes: [.FileName(fileName: displayName)],
                alternativeRepresentations: []
            )
        }
        let dimensions = PixelDimensions(
            width: record.mediaWidth ?? defaultDimension(for: kind),
            height: record.mediaHeight ?? defaultDimension(for: kind)
        )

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

        let duration = record.mediaDuration ?? 0.0
        var attributes: [TelegramMediaFileAttribute] = []
        var mimeType = record.mediaMimeType ?? ""
        switch kind {
        case .photo:
            return nil
        case .sticker:
            attributes = [
                .Sticker(displayText: record.mediaEmoji ?? "", packReference: nil, maskData: nil),
                .ImageSize(size: dimensions)
            ]
            if mimeType.isEmpty {
                mimeType = "image/webp"
            }
        case .animatedSticker:
            attributes = [
                .Sticker(displayText: record.mediaEmoji ?? "", packReference: nil, maskData: nil),
                .ImageSize(size: dimensions),
                .FileName(fileName: "sticker.tgs"),
                .Animated
            ]
            mimeType = "application/x-tgsticker"
        case .videoSticker:
            attributes = [
                .Sticker(displayText: record.mediaEmoji ?? "", packReference: nil, maskData: nil),
                .ImageSize(size: dimensions),
                .FileName(fileName: "sticker.webm")
            ]
            mimeType = "video/webm"
        case .gif:
            attributes = [
                .Animated,
                .Video(duration: duration, size: dimensions, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil),
                .FileName(fileName: "animation.mp4")
            ]
            if mimeType.isEmpty {
                mimeType = "video/mp4"
            }
        case .video:
            attributes = [
                .Video(duration: duration, size: dimensions, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil),
                .FileName(fileName: "video.mp4")
            ]
            if mimeType.isEmpty {
                mimeType = "video/mp4"
            }
        case .videoMessage:
            attributes = [
                .Video(duration: duration, size: dimensions, flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil),
                .FileName(fileName: "video.mp4")
            ]
            if mimeType.isEmpty {
                mimeType = "video/mp4"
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
        }
    }

    private static func defaultDimension(for kind: MessageSavingMediaKind) -> Int32 {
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

    private static func stableId(_ string: String) -> Int64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int64(bitPattern: hash & 0x7fffffffffffffff)
    }
}
