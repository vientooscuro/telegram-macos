import Foundation

public struct DocumentRelayArchiveMessage: Equatable {
    public let messageId: Int32
    public let text: String
    public let senderId: Int64?
    public let date: Int32
    public let outgoing: Bool

    public init(messageId: Int32, text: String, senderId: Int64?, date: Int32, outgoing: Bool) {
        self.messageId = messageId
        self.text = text
        self.senderId = senderId
        self.date = date
        self.outgoing = outgoing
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
    private static let magic = Data([68, 79, 67, 65, 82, 67, 72, 1])

    public static func encode(_ page: DocumentRelayArchivePage) -> Data? {
        guard (0 ... maximumOffset).contains(page.nextOffset), page.messages.count <= maximumMessages else { return nil }
        var writer = DocumentWireWriter(data: magic)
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
        }
        return writer.data.count <= maximumReplyBytes ? writer.data : nil
    }

    static func decode(_ data: Data) -> DocumentRelayArchivePage? {
        guard data.count <= maximumReplyBytes, data.starts(with: magic) else { return nil }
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
                messages.append(.init(messageId: messageId, text: text, senderId: sender == 0 ? nil : sender, date: date, outgoing: outgoing == 1))
            }
            guard reader.offset == data.count else { throw DocumentWireError.invalid }
            return DocumentRelayArchivePage(messages: messages, hasMore: hasMore == 1, nextOffset: nextOffset)
        }
    }
}
