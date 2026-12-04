import Foundation
public enum DocumentSavedMessageKind: String { case deleted, edited }
public enum DocumentSavedMessageMediaKind: String { case photo, sticker, animatedSticker, videoSticker, gif, video, videoMessage }
public enum DocumentSavedMessagesCursorState: Int32 { case start, firstRecordOrEnd, record, afterRecord, trailing }
public struct DocumentStickerJSONLIdentity {
    public let device: UInt64 = 1, inode: UInt64 = 2, size: Int64 = 42, modifiedSeconds: Int64 = 3, modifiedNanoseconds: Int64 = 4, changedSeconds: Int64 = 5, changedNanoseconds: Int64 = 6
    public init(device: UInt64 = 1, inode: UInt64 = 2, size: Int64 = 42, modifiedSeconds: Int64 = 3, modifiedNanoseconds: Int64 = 4, changedSeconds: Int64 = 5, changedNanoseconds: Int64 = 6) {}
}
public struct Record {
    public let id: String = "event", accountPeerId: Int64, peerId: Int64 = 7, messageId: Int32 = 8, namespace: Int32 = 9, date: Int32 = 10, authorId: Int64? = 11, authorName: String = "author", text: String = "text", kind: DocumentSavedMessageKind = .edited, savedAt: Int32 = 12, topicId: Int64 = 13, attachmentName: String? = "asset.jpg", mediaKind: DocumentSavedMessageMediaKind? = .photo, mediaMimeType: String? = "image/jpeg", mediaEmoji: String? = "e", mediaWidth: Int32? = 14, mediaHeight: Int32? = 15, mediaDuration: Double? = 16, isSyntheticText: Bool
    public init(accountPeerId: Int64, isSyntheticText: Bool) { self.accountPeerId = accountPeerId; self.isSyntheticText = isSyntheticText }
}
public struct DocumentSavedMessagesFilePage {
    public let identity = DocumentStickerJSONLIdentity(), nextOffset: Int64, continuation: DocumentSavedMessagesCursorState, complete: Bool, records: [Record], isValid: Bool
    public init(records: [Record], isValid: Bool = true, nextOffset: Int64 = 42, continuation: DocumentSavedMessagesCursorState = .trailing, complete: Bool = true) { self.records = records; self.isValid = isValid; self.nextOffset = nextOffset; self.continuation = continuation; self.complete = complete }
}

public final class DocumentCancellation {
    public init() {}
    public func cancel() {}
}
public final class DocumentClient {
    public static let fast = DocumentClient()
    public func parseSavedMessagesFile(file: FileHandle, offset: Int64, expected: DocumentStickerJSONLIdentity?, continuation: DocumentSavedMessagesCursorState, completion: @escaping (DocumentSavedMessagesFilePage?) -> Void) -> DocumentCancellation { DocumentCancellation() }
}
