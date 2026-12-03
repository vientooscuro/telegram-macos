import CoreServices
import Foundation
import ImageDecodeXPC
import ImageIO
import MediaDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramCore

enum MessageMediaInfo {
    static func media(in message: Message) -> Media? {
        return message.effectiveMedia.first { item in
            if item is TelegramMediaImage { return true }
            guard let file = item as? TelegramMediaFile else { return false }
            return !file.isSticker && !file.isAnimatedSticker && !file.isVideoSticker
        }
    }

    static func report(for media: Media, resources: TelegramEngine.Resources) -> Signal<String?, NoError> {
        return Signal<String?, NoError> { subscriber in
            let finish: (String?) -> Void = { report in
                subscriber.putNext(report)
                subscriber.putCompletion()
            }
            if let image = media as? TelegramMediaImage, let representation = largestImageRepresentation(image.representations) {
                let path = resources.completedResourcePath(id: .init(representation.resource.id))
                let actual = path.flatMap(imageMetadata)
                finish(format([
                    (L.messageInfo.type, L.messageInfo.image),
                    (L.messageInfo.format, actual?.format),
                    (L.messageInfo.resolution, actual?.resolution ?? resolution(width: Int(representation.dimensions.width), height: Int(representation.dimensions.height))),
                    (L.messageInfo.size, bytes(size(at: path) ?? representation.resource.size))
                ], downloaded: path != nil))
            } else if let file = media as? TelegramMediaFile {
                let declared = FileMetadata(file)
                let path = resources.completedResourcePath(id: .init(file.resource.id), pathExtension: declared.pathExtension)
                if declared.isTimed, let path {
                    MediaDecodeClient.shared.metadata(path: path) { result in
                        finish(declared.report(path: path, metadata: try? result.get()))
                    }
                } else {
                    finish(declared.report(path: path, metadata: nil))
                }
            } else {
                finish(nil)
            }
            return EmptyDisposable
        }
        |> runOn(Queue.concurrentDefaultQueue())
        |> deliverOnMainQueue
    }

    private struct FileMetadata {
        let file: TelegramMediaFile
        let video: Bool
        let audio: Bool
        let animation: Bool
        let declaredCodec: String?

        init(_ file: TelegramMediaFile) {
            self.file = file
            var video = false
            var audio = false
            var animation = false
            var declaredCodec: String?
            for attribute in file.attributes {
                switch attribute {
                case let .Video(_, _, _, _, _, codec):
                    video = true
                    declaredCodec = codec
                case .Audio: audio = true
                case .Animated: animation = true
                default: break
                }
            }
            self.video = video
            self.audio = audio
            self.animation = animation
            self.declaredCodec = declaredCodec
        }

        var isTimed: Bool { video || audio }

        var pathExtension: String? {
            guard isTimed else { return nil }
            return UTTypeCreatePreferredIdentifierForTag(kUTTagClassMIMEType, file.mimeType as CFString, nil)
                .map { $0.takeRetainedValue() }
                .flatMap { UTTypeCopyPreferredTagWithClass($0, kUTTagClassFilenameExtension)?.takeRetainedValue() as String? }
                ?? (video ? "mp4" : "m4a")
        }

        func report(path: String?, metadata: MediaDecodeMetadata?) -> String {
            let kind: String
            if video {
                kind = animation ? L.messageInfo.animation : L.messageInfo.video
            } else if audio {
                kind = L.messageInfo.audio
            } else {
                kind = file.mimeType.hasPrefix("image/") ? L.messageInfo.image : L.messageInfo.file
            }
            var rows: [(String, String?)] = [(L.messageInfo.type, kind), (L.messageInfo.format, file.mimeType.isEmpty ? nil : file.mimeType)]
            let byteCount = size(at: path) ?? file.size
            let declaredSize = file.dimensions.flatMap { resolution(width: Int($0.width), height: Int($0.height)) }
            if isTimed {
                let actualDuration = metadata.flatMap { $0.duration > 0 ? $0.duration : nil }
                let duration = actualDuration ?? file.duration
                if video {
                    let actualSize = metadata.flatMap { resolution(width: Int($0.displaySize.width.rounded()), height: Int($0.displaySize.height.rounded())) }
                    rows.append((L.messageInfo.resolution, actualSize ?? declaredSize))
                }
                rows.append((L.messageInfo.duration, duration.flatMap(durationString)))
                rows.append((L.messageInfo.size, bytes(byteCount)))
                if video {
                    rows.append((L.messageInfo.frameRate, metadata.flatMap { $0.frameRate > 0 ? String(format: "%.2f fps", $0.frameRate) : nil }))
                }
                let bitRate = metadata?.bitRate ?? averageBitRate(bytes: byteCount, duration: duration)
                rows.append((L.messageInfo.bitrate, bitRate.flatMap(bitRateString)))
                if video {
                    rows.append((L.messageInfo.videoCodec, metadata?.videoCodec.flatMap(videoCodecName) ?? declaredCodec.map(declaredCodecName)))
                }
                if !animation {
                    rows.append((L.messageInfo.audioCodec, metadata?.audioCodec.flatMap(audioCodecName)))
                }
            } else {
                let actual = path.flatMap(imageMetadata)
                rows.append((L.messageInfo.resolution, actual?.resolution ?? declaredSize))
                rows.append((L.messageInfo.size, bytes(byteCount)))
            }
            return format(rows, downloaded: path != nil)
        }
    }

    private static func imageMetadata(at path: String) -> (resolution: String?, format: String?)? {
        guard let source = remoteImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let type = remoteImageSourceGetType(source)
        let format = type.flatMap { UTTypeCopyPreferredTagWithClass($0, kUTTagClassFilenameExtension)?.takeRetainedValue() as String? }?.uppercased() ?? type.map { $0 as String }
        let details = remoteImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        var width = (details?[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue
        var height = (details?[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue
        if let orientation = (details?[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, (5 ... 8).contains(orientation) {
            swap(&width, &height)
        }
        return (resolution(width: width, height: height), format)
    }

    private static func format(_ rows: [(String, String?)], downloaded: Bool) -> String {
        let report = rows.map { "\($0.0): \($0.1 ?? L.messageInfo.unknown)" }.joined(separator: "\n")
        return downloaded ? report : report + "\n\n" + L.messageInfo.declaredOnly
    }

    private static func resolution(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width) × \(height)"
    }

    private static func size(at path: String?) -> Int64? {
        guard let path, let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    private static func bytes(_ size: Int64?) -> String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private static func durationString(_ duration: Double) -> String? {
        guard duration.isFinite, duration > 0 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = .pad
        return formatter.string(from: duration)
    }

    private static func averageBitRate(bytes: Int64?, duration: Double?) -> Double? {
        guard let bytes, bytes > 0, let duration, duration.isFinite, duration > 0 else { return nil }
        return Double(bytes) * 8 / duration
    }

    private static func bitRateString(_ bitRate: Double) -> String? {
        guard bitRate.isFinite, bitRate > 0 else { return nil }
        return bitRate >= 1_000_000 ? String(format: "%.2f Mbps", bitRate / 1_000_000) : String(format: "%.0f kbps", bitRate / 1000)
    }

    private static func fourCC(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    private static func videoCodecName(_ code: UInt32) -> String? {
        let name = fourCC(code)
        return name.isEmpty ? nil : declaredCodecName(name)
    }

    private static func declaredCodecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "h264", "avc", "avc1", "avc3": return "H.264 / AVC"
        case "h265", "hevc", "hvc1", "hev1": return "H.265 / HEVC"
        case "av1", "av01": return "AV1"
        case "vp9", "vp09": return "VP9"
        case "vp8", "vp08": return "VP8"
        case "mp4v": return "MPEG-4 Video"
        default: return codec
        }
    }

    private static func audioCodecName(_ code: UInt32) -> String? {
        let name = fourCC(code)
        switch name.lowercased() {
        case "": return nil
        case "aac", "mp4a": return "AAC"
        case "opus": return "Opus"
        case ".mp3": return "MP3"
        case "alac": return "ALAC"
        case "flac": return "FLAC"
        default: return name
        }
    }
}
