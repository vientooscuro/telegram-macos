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
    public let kind: MessageSavingKind
    public let mediaPath: String?
    public init(id: String, accountPeerId: Int64, peerId: Int64, messageId: Int32, namespace: Int32 = 0, date: Int32, text: String, savedAt: Int32? = nil, kind: MessageSavingKind = .deleted, mediaPath: String? = nil) {
        self.id = id; self.accountPeerId = accountPeerId; self.peerId = peerId; self.messageId = messageId
        self.namespace = namespace; self.date = date; self.savedAt = savedAt ?? date; self.text = text; self.kind = kind; self.mediaPath = mediaPath
    }
    public func withMediaPath(_ path: String?) -> MessageSavingRecord {
        .init(id: id, accountPeerId: accountPeerId, peerId: peerId, messageId: messageId, namespace: namespace, date: date, text: text, savedAt: savedAt, kind: kind, mediaPath: path)
    }
}
