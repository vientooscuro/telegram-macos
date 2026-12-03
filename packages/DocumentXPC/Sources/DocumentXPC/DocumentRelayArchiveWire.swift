import Foundation

public struct DocumentRelayArchiveMessage: Equatable {
    public let messageId: Int32
    public let text: String
    public let senderId: Int64?
    public let date: Int32
    public let outgoing: Bool
    public let media: DocumentRelayArchiveMedia?

    public init(messageId: Int32, text: String, senderId: Int64?, date: Int32, outgoing: Bool, media: DocumentRelayArchiveMedia? = nil) {
        self.messageId = messageId
        self.text = text
        self.senderId = senderId
        self.date = date
        self.outgoing = outgoing
        self.media = media
    }
}

public struct DocumentRelayArchivePage: Equatable {
    public let messages: [DocumentRelayArchiveMessage]
    public let hasMore: Bool
    public let nextOffset: Int

    public init(messages: [DocumentRelayArchiveMessage], hasMore: Bool, nextOffset: Int) {
        self.messages = messages
        self.hasMore = hasMore
        self.nextOffset = nextOffset
    }

    func acceptsCursor(offset: Int, limit: Int) -> Bool {
        guard (0 ... DocumentRelayArchiveWire.maximumOffset).contains(offset),
              (1 ... DocumentRelayArchiveWire.maximumMessages).contains(limit),
              nextOffset >= offset, nextOffset <= DocumentRelayArchiveWire.maximumOffset else { return false }
        let scanned = nextOffset - offset
        return messages.count <= scanned && scanned <= limit && (hasMore ? scanned == limit : scanned < limit)
    }
}

public enum DocumentRelayArchiveWire {
    public static let maximumInputBytes = 4 * 1024 * 1024
    static let maximumReplyBytes = 4 * 1024 * 1024
    public static let maximumMessages = 200
    public static let maximumTextBytes = 16_384
    public static let maximumOffset = Int(Int32.max)
    private static let legacyMagic = Data([68, 79, 67, 65, 82, 67, 72, 1])
    private static let mediaMagic = Data([68, 79, 67, 65, 82, 67, 72, 2])

    public static func encode(_ page: DocumentRelayArchivePage) -> Data? {
        guard (0 ... maximumOffset).contains(page.nextOffset), page.messages.count <= maximumMessages else { return nil }
        let containsMedia = page.messages.contains { $0.media != nil }
        var writer = DocumentWireWriter(data: containsMedia ? mediaMagic : legacyMagic)
        writer.integer(page.nextOffset)
        writer.integer(page.hasMore ? 1 : 0)
        writer.integer(page.messages.count)
        var ids = Set<Int32>()
        for message in page.messages {
            guard message.messageId > 0, message.date > 0, message.senderId != 0,
                  message.text.utf8.count <= maximumTextBytes, ids.insert(message.messageId).inserted else { return nil }
            writer.integer(Int(message.messageId))
            writer.integer(Int(message.date))
            let sender = UInt64(bitPattern: message.senderId ?? 0)
            writer.integer(Int(UInt32(truncatingIfNeeded: sender)))
            writer.integer(Int(sender >> 32))
            writer.integer(message.outgoing ? 1 : 0)
            writer.string(message.text)
            if containsMedia {
                if let media = message.media {
                    guard media.isValid else { return nil }
                    writer.integer(1)
                    writer.string(media.kind.rawValue)
                    writer.string(media.mimeType)
                    writer.integer(Int(media.size))
                    writer.integer(Int(media.width ?? 0))
                    writer.integer(Int(media.height ?? 0))
                    writer.number(media.duration ?? -1)
                    writer.string(media.emoji ?? "")
                } else {
                    writer.integer(0)
                }
            }
        }
        return writer.data.count <= maximumReplyBytes ? writer.data : nil
    }

    static func decode(_ data: Data) -> DocumentRelayArchivePage? {
        let containsMedia = data.starts(with: mediaMagic)
        guard data.count <= maximumReplyBytes, containsMedia || data.starts(with: legacyMagic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let nextOffset = try reader.integer()
            let hasMore = try reader.integer()
            let count = try reader.integer()
            guard nextOffset <= maximumOffset, hasMore <= 1, count <= maximumMessages else { throw DocumentWireError.invalid }
            var messages: [DocumentRelayArchiveMessage] = []
            var ids = Set<Int32>()
            for _ in 0..<count {
                guard let messageId = Int32(exactly: try reader.integer()), messageId > 0,
                      let date = Int32(exactly: try reader.integer()), date > 0,
                      ids.insert(messageId).inserted else { throw DocumentWireError.invalid }
                let low = UInt64(try reader.integer())
                let high = UInt64(try reader.integer())
                let sender = Int64(bitPattern: (high << 32) | low)
                let outgoing = try reader.integer()
                guard outgoing <= 1 else { throw DocumentWireError.invalid }
                let text = try reader.string(limit: maximumTextBytes)
                let media = containsMedia ? try decodeMedia(&reader) : nil
                messages.append(.init(messageId: messageId, text: text, senderId: sender == 0 ? nil : sender, date: date, outgoing: outgoing == 1, media: media))
            }
            guard reader.offset == data.count else { throw DocumentWireError.invalid }
            return DocumentRelayArchivePage(messages: messages, hasMore: hasMore == 1, nextOffset: nextOffset)
        }
    }

    private static func decodeMedia(_ reader: inout DocumentWireReader) throws -> DocumentRelayArchiveMedia? {
        let present = try reader.integer()
        if present == 0 { return nil }
        guard present == 1,
              let kind = DocumentRelayArchiveMediaKind(rawValue: try reader.string(limit: 16)) else { throw DocumentWireError.invalid }
        let mime = try reader.string(limit: DocumentRelayArchiveMedia.maximumMIMEBytes)
        let size = Int64(try reader.integer())
        guard let width = Int32(exactly: try reader.integer()), let height = Int32(exactly: try reader.integer()) else {
            throw DocumentWireError.invalid
        }
        let duration = try reader.number()
        let emoji = try reader.string(limit: DocumentRelayArchiveMedia.maximumEmojiBytes)
        let media = DocumentRelayArchiveMedia(kind: kind, mimeType: mime, size: size,
            width: width == 0 ? nil : width, height: height == 0 ? nil : height,
            duration: duration == -1 ? nil : duration, emoji: emoji.isEmpty ? nil : emoji)
        guard media.isValid else { throw DocumentWireError.invalid }
        return media
    }
}
