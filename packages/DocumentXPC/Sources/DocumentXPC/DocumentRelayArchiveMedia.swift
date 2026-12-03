import Foundation

public enum DocumentRelayArchiveMediaKind: String, Equatable, Codable, CaseIterable {
    case photo, sticker, animatedSticker, videoSticker, gif, video, videoMessage, document, audio, voice
}

public struct DocumentRelayArchiveMedia: Equatable, Codable {
    public static let maximumSize: Int64 = 32 * 1024 * 1024
    static let maximumMIMEBytes = 255
    static let maximumEmojiBytes = 256

    public let kind: DocumentRelayArchiveMediaKind
    public let mimeType: String
    public let size: Int64
    public let width: Int32?
    public let height: Int32?
    public let duration: Double?
    public let emoji: String?

    public init(kind: DocumentRelayArchiveMediaKind, mimeType: String, size: Int64, width: Int32? = nil, height: Int32? = nil, duration: Double? = nil, emoji: String? = nil) {
        self.kind = kind
        self.mimeType = mimeType
        self.size = size
        self.width = width
        self.height = height
        self.duration = duration
        self.emoji = emoji
    }

    public var fileExtension: String {
        switch mimeType.lowercased() {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "application/x-tgsticker": return "tgs"
        case "video/webm": return "webm"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-matroska": return "mkv"
        case "audio/ogg", "application/ogg": return "ogg"
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "application/pdf": return "pdf"
        case "application/zip": return "zip"
        default: return "bin"
        }
    }

    public var isValid: Bool {
        guard (1...Self.maximumSize).contains(size), mimeType.utf8.count <= Self.maximumMIMEBytes,
              width.map({ (1...32768).contains($0) }) != false,
              height.map({ (1...32768).contains($0) }) != false,
              duration.map({ $0.isFinite && (0...Double(Int32.max)).contains($0) }) != false,
              emoji.map({ value in
                  value.utf8.count <= Self.maximumEmojiBytes &&
                      !value.unicodeScalars.contains { $0.value < 0x20 || (0x7f...0x9f).contains($0.value) }
              }) != false else { return false }
        let mime = mimeType.lowercased()
        let parts = mime.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                (97...122).contains(byte) || (48...57).contains(byte) || [43, 45, 46, 95].contains(byte)
            }
        }) else { return false }
        switch kind {
        case .photo, .sticker:
            return mime.hasPrefix("image/")
        case .animatedSticker:
            return mime == "application/x-tgsticker"
        case .videoSticker:
            return mime == "video/webm"
        case .gif:
            return mime.hasPrefix("video/") || mime == "image/gif"
        case .video, .videoMessage:
            return mime.hasPrefix("video/")
        case .audio, .voice:
            return mime.hasPrefix("audio/") || mime == "application/ogg"
        case .document:
            return true
        }
    }
}
