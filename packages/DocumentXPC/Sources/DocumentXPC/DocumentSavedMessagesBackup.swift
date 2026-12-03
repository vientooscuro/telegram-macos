import Foundation

public enum DocumentSavedMessageKind: String, Codable {
    case deleted, edited
}

public enum DocumentSavedMessageMediaKind: String, Codable {
    case photo, sticker, animatedSticker, videoSticker, gif, video, videoMessage
}

public struct DocumentSavedMessageRecord: Codable, Equatable {
    public let id: String
    public let accountPeerId: Int64
    public let peerId: Int64
    public let messageId: Int32
    public let namespace: Int32
    public let date: Int32
    public let authorId: Int64?
    public let authorName: String
    public let text: String
    public let kind: DocumentSavedMessageKind
    public let savedAt: Int32
    public let topicId: Int64
    public let attachmentName: String?
    public let mediaKind: DocumentSavedMessageMediaKind?
    public let mediaMimeType: String?
    public let mediaEmoji: String?
    public let mediaWidth: Int32?
    public let mediaHeight: Int32?
    public let mediaDuration: Double?

    public init(id: String, accountPeerId: Int64, peerId: Int64, messageId: Int32, namespace: Int32, date: Int32, authorId: Int64?, authorName: String, text: String, kind: DocumentSavedMessageKind, savedAt: Int32, topicId: Int64, attachmentName: String?, mediaKind: DocumentSavedMessageMediaKind?, mediaMimeType: String?, mediaEmoji: String?, mediaWidth: Int32?, mediaHeight: Int32?, mediaDuration: Double?) {
        self.id = id
        self.accountPeerId = accountPeerId
        self.peerId = peerId
        self.messageId = messageId
        self.namespace = namespace
        self.date = date
        self.authorId = authorId
        self.authorName = authorName
        self.text = text
        self.kind = kind
        self.savedAt = savedAt
        self.topicId = topicId
        self.attachmentName = attachmentName
        self.mediaKind = mediaKind
        self.mediaMimeType = mediaMimeType
        self.mediaEmoji = mediaEmoji
        self.mediaWidth = mediaWidth
        self.mediaHeight = mediaHeight
        self.mediaDuration = mediaDuration
    }

    public var isValid: Bool {
        !id.isEmpty && id.utf8.count <= 1024 && authorName.utf8.count <= 4096 && text.utf8.count <= DocumentSavedMessagesBackup.maximumTextBytes && (mediaMimeType?.utf8.count ?? 0) <= 1024 && (mediaEmoji?.utf8.count ?? 0) <= 1024 && (mediaDuration?.isFinite ?? true) && (attachmentName.map(DocumentSavedMessagesBackup.isValidAttachmentName) ?? true)
    }
}

public struct DocumentSavedMessagesBackup: Codable, Equatable {
    public static let maximumInputBytes = 64 * 1024 * 1024
    public static let maximumReplyBytes = 80 * 1024 * 1024
    public static let maximumRecords = 200_000
    public static let maximumTextBytes = 128 * 1024
    public let records: [DocumentSavedMessageRecord]

    public init(records: [DocumentSavedMessageRecord]) {
        self.records = records
    }

    public var isValid: Bool {
        records.count <= Self.maximumRecords && records.allSatisfy(\.isValid)
    }

    public static func isValidAttachmentName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 && name.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 32 && scalar.value != 127 && scalar.value != 47 && scalar.value != 92
        }
    }
}

public extension DocumentClient {
    @discardableResult
    func parseSavedMessagesBackup(_ data: Data, completion: @escaping (DocumentSavedMessagesBackup?) -> Void) -> DocumentCancellation {
        parseNativeValue(data: data, kind: .savedMessagesBackup, decode: { data in
            guard data.count <= DocumentSavedMessagesBackup.maximumReplyBytes,
                  let result = DocumentWire.decode(DocumentSavedMessagesBackup.self, data: data), result.isValid else { return nil }
            return result
        }, completion: completion)
    }
}

public enum DocumentSavedMessagesFileLimits {
    public static let maximumFileBytes: Int64 = 8 * 1024 * 1024 * 1024
    public static let maximumScanBytes = 4 * 1024 * 1024
    public static let maximumRecordBytes = 1024 * 1024
    public static let maximumReplyBytes = 8 * 1024 * 1024
    public static let maximumBatch = 256
}

public struct DocumentSavedMessagesFilePage: Codable {
    public let identity: DocumentStickerJSONLIdentity
    public let nextOffset: Int64
    public let records: [DocumentSavedMessageRecord]
    public let complete: Bool

    public init(identity: DocumentStickerJSONLIdentity, nextOffset: Int64, records: [DocumentSavedMessageRecord], complete: Bool) {
        self.identity = identity
        self.nextOffset = nextOffset
        self.records = records
        self.complete = complete
    }

    public var isValid: Bool {
        identity.size > 0 && identity.size <= DocumentSavedMessagesFileLimits.maximumFileBytes && nextOffset >= 0 && nextOffset <= identity.size && records.count <= DocumentSavedMessagesFileLimits.maximumBatch && records.allSatisfy(\.isValid) && complete == (nextOffset == identity.size)
    }
}
