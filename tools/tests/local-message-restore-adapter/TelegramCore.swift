import Foundation
public enum MessageSavingKind: String { case deleted, edited }
public enum MessageSavingMediaKind: String { case photo, sticker, animatedSticker, videoSticker, gif, video, videoMessage }
public struct MessageSavingRecord {
    public let id: String, accountPeerId: Int64, peerId: Int64, messageId: Int32, namespace: Int32, date: Int32, authorId: Int64?, authorName: String, text: String, kind: MessageSavingKind, savedAt: Int32, topicId: Int64, mediaPath: String?, mediaKind: MessageSavingMediaKind?, mediaMimeType: String?, mediaEmoji: String?, mediaWidth: Int32?, mediaHeight: Int32?, mediaDuration: Double?
    public init(id: String, accountPeerId: Int64, peerId: Int64, messageId: Int32, namespace: Int32, date: Int32, authorId: Int64?, authorName: String, text: String, kind: MessageSavingKind, savedAt: Int32, topicId: Int64, mediaPath: String?, mediaKind: MessageSavingMediaKind?, mediaMimeType: String?, mediaEmoji: String?, mediaWidth: Int32?, mediaHeight: Int32?, mediaDuration: Double?) {
        self.id = id; self.accountPeerId = accountPeerId; self.peerId = peerId; self.messageId = messageId; self.namespace = namespace; self.date = date; self.authorId = authorId; self.authorName = authorName; self.text = text; self.kind = kind; self.savedAt = savedAt; self.topicId = topicId; self.mediaPath = mediaPath; self.mediaKind = mediaKind; self.mediaMimeType = mediaMimeType; self.mediaEmoji = mediaEmoji; self.mediaWidth = mediaWidth; self.mediaHeight = mediaHeight; self.mediaDuration = mediaDuration
    }
}
