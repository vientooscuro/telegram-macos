import Foundation
public enum MessageSavingKind: String, Codable { case deleted, edited }
public struct MessageSavingRecord: Codable, Equatable {
    public let id: String
    public let accountPeerId: Int64
    public let peerId: Int64
    public let messageId: Int32
    public let namespace: Int32
    public let date: Int32
    public let savedAt: Int32
    public let text: String
    public let authorName: String
    public let kind: MessageSavingKind
    public let mediaPath: String?
    public let isSyntheticText: Bool
    public init(id: String, accountPeerId: Int64, peerId: Int64, messageId: Int32, namespace: Int32 = 0, date: Int32, text: String, authorName: String = "", savedAt: Int32? = nil, kind: MessageSavingKind = .deleted, mediaPath: String? = nil, isSyntheticText: Bool = false) {
        self.id = id; self.accountPeerId = accountPeerId; self.peerId = peerId; self.messageId = messageId
        self.namespace = namespace; self.date = date; self.savedAt = savedAt ?? date; self.text = text; self.authorName = authorName; self.kind = kind; self.mediaPath = mediaPath; self.isSyntheticText = isSyntheticText
    }
    public func withMediaPath(_ path: String?) -> MessageSavingRecord {
        .init(id: id, accountPeerId: accountPeerId, peerId: peerId, messageId: messageId, namespace: namespace, date: date, text: text, authorName: authorName, savedAt: savedAt, kind: kind, mediaPath: path, isSyntheticText: isSyntheticText)
    }
    private enum CodingKeys: String, CodingKey { case id, accountPeerId, peerId, messageId, namespace, date, savedAt, text, authorName, kind, mediaPath, isSyntheticText }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        accountPeerId = try values.decode(Int64.self, forKey: .accountPeerId)
        peerId = try values.decode(Int64.self, forKey: .peerId)
        messageId = try values.decode(Int32.self, forKey: .messageId)
        namespace = try values.decode(Int32.self, forKey: .namespace)
        date = try values.decode(Int32.self, forKey: .date)
        savedAt = try values.decode(Int32.self, forKey: .savedAt)
        text = try values.decode(String.self, forKey: .text)
        authorName = try values.decode(String.self, forKey: .authorName)
        kind = try values.decode(MessageSavingKind.self, forKey: .kind)
        mediaPath = try values.decodeIfPresent(String.self, forKey: .mediaPath)
        isSyntheticText = try values.decodeIfPresent(Bool.self, forKey: .isSyntheticText) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(accountPeerId, forKey: .accountPeerId); try values.encode(peerId, forKey: .peerId)
        try values.encode(messageId, forKey: .messageId); try values.encode(namespace, forKey: .namespace); try values.encode(date, forKey: .date)
        try values.encode(savedAt, forKey: .savedAt); try values.encode(text, forKey: .text); try values.encode(authorName, forKey: .authorName)
        try values.encode(kind, forKey: .kind); try values.encodeIfPresent(mediaPath, forKey: .mediaPath)
        if isSyntheticText { try values.encode(true, forKey: .isSyntheticText) }
    }
}
