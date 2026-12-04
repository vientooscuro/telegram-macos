import DocumentXPC
import Foundation

enum DocumentSavedMessagesBackupParser {
    struct SourceRecord: Decodable {
        let id: String
        let accountPeerId: Int64
        let peerId: Int64
        let messageId: Int32
        let namespace: Int32
        let date: Int32
        let authorId: Int64?
        let authorName: String
        let text: String
        let kind: DocumentSavedMessageKind
        let savedAt: Int32
        let topicId: Int64
        let mediaPath: String?
        let mediaKind: DocumentSavedMessageMediaKind?
        let mediaMimeType: String?
        let mediaEmoji: String?
        let mediaWidth: Int32?
        let mediaHeight: Int32?
        let mediaDuration: Double?
        let isSyntheticText: Bool?

        func validated(legacy: Bool = false) -> DocumentSavedMessageRecord? {
            var name: String?
            if let mediaPath, !legacy {
                guard !mediaPath.isEmpty, mediaPath.utf8.count <= 4096,
                      !mediaPath.contains("\\"), !mediaPath.hasSuffix("/"),
                      let last = mediaPath.split(separator: "/", omittingEmptySubsequences: false).last else { return nil }
                let candidate = String(last)
                guard DocumentSavedMessagesBackup.isValidAttachmentName(candidate) else { return nil }
                name = candidate
            }
            let record = DocumentSavedMessageRecord(id: id, accountPeerId: accountPeerId, peerId: peerId, messageId: messageId, namespace: namespace, date: date, authorId: authorId, authorName: authorName, text: text, kind: kind, savedAt: savedAt, topicId: topicId, attachmentName: name, mediaKind: mediaKind, mediaMimeType: mediaMimeType, mediaEmoji: mediaEmoji, mediaWidth: mediaWidth, mediaHeight: mediaHeight, mediaDuration: mediaDuration, isSyntheticText: isSyntheticText ?? false, sourceMediaPath: mediaPath, sourceMetadataVersion: legacy ? 2 : 1)
            return (legacy ? record.isValidLegacy : record.isValid) ? record : nil
        }
    }

    private struct SourceRecords: Decodable {
        let records: [SourceRecord]

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            if let count = container.count, count > DocumentSavedMessagesBackup.maximumRecords {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Too many records")
            }
            var records: [SourceRecord] = []
            while !container.isAtEnd {
                guard records.count < DocumentSavedMessagesBackup.maximumRecords else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Too many records")
                }
                records.append(try container.decode(SourceRecord.self))
            }
            self.records = records
        }
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentSavedMessagesBackup.maximumInputBytes,
              let source = try? JSONDecoder().decode(SourceRecords.self, from: data).records else { return nil }
        var records: [DocumentSavedMessageRecord] = []
        records.reserveCapacity(source.count)
        for item in source {
            guard let record = item.validated() else { return nil }
            records.append(record)
        }
        let result = DocumentSavedMessagesBackup(records: records)
        guard result.isValid, let encoded = try? JSONEncoder().encode(result), encoded.count <= DocumentSavedMessagesBackup.maximumReplyBytes else { return nil }
        return encoded
    }
}
