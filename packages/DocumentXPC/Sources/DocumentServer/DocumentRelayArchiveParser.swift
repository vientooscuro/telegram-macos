import Foundation
import DocumentXPC

enum DocumentRelayArchiveParser {
    private struct Page: Decodable {
        struct Message: Decodable {
            let messageId: Int32
            let text: String
            let senderId: Int64?
            let date: String
            let outgoing: Bool
            let media: DocumentRelayArchiveMedia?
            let mediaUnsupported: Bool
            let metadata: DocumentRelayArchiveMetadata?

            private enum CodingKeys: String, CodingKey { case messageId, text, senderId, date, outgoing, media, metadata }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                messageId = try fields.decode(Int32.self, forKey: .messageId)
                text = try fields.decode(String.self, forKey: .text)
                senderId = try fields.decodeIfPresent(Int64.self, forKey: .senderId)
                date = try fields.decode(String.self, forKey: .date)
                outgoing = try fields.decode(Bool.self, forKey: .outgoing)
                let candidate = try? fields.decode(DocumentRelayArchiveMedia.self, forKey: .media)
                media = candidate?.isValid == true ? candidate : nil
                mediaUnsupported = fields.contains(.media) && (try? fields.decodeNil(forKey: .media)) == false && media == nil
                let candidateMetadata = try? fields.decode(DocumentRelayArchiveMetadata.self, forKey: .metadata)
                let metadataPresent = fields.contains(.metadata) && (try? fields.decodeNil(forKey: .metadata)) == false
                metadata = candidateMetadata?.isValid(for: text) == true ? candidateMetadata : (metadataPresent ? .incompletePlaceholder : nil)
            }
        }

        let archiveScope: String
        let messages: [Message]
        let hasMore: Bool
        let nextOffset: Int
        let paginationVersion: Int?
        let paging: String?
        let scannedCount: Int?
        let nextCursor: String?
    }

    private struct Cursor: Decodable {
        let v: Int
        let a: Int64
        let p: Int64
        let t: Int64
        let i: Int64
    }

    private static func parseCursor(_ token: String) -> DocumentRelayArchiveCursor? {
        guard !token.isEmpty, token.utf8.count <= 256,
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        let padded = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - token.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), let value = try? JSONDecoder().decode(Cursor.self, from: data), value.v == 1,
              value.a > 0, value.p != 0, value.i > 0,
              (-62_135_596_800_000_000...253_402_300_799_999_999).contains(value.t) else { return nil }
        let canonical = "{\"v\":1,\"a\":\(value.a),\"p\":\(value.p),\"t\":\(value.t),\"i\":\(value.i)}"
        guard data == Data(canonical.utf8), data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == token else { return nil }
        return DocumentRelayArchiveCursor(token: token, accountId: value.a, peerId: value.p, timestampMicros: value.t, messageId: value.i)
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayArchiveWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let page = try? decoder.decode(Page.self, from: data),
              page.archiveScope == "account-v1",
              page.messages.count <= DocumentRelayArchiveWire.maximumMessages else { return nil }
        let cursor: DocumentRelayArchiveCursor?
        if let version = page.paginationVersion {
            guard version == 1, page.paging == "keyset", let scanned = page.scannedCount,
                  (0...DocumentRelayArchiveWire.maximumMessages).contains(scanned), page.messages.count <= scanned,
                  (!page.hasMore || scanned > 0) else { return nil }
            if let token = page.nextCursor {
                guard page.hasMore, let value = parseCursor(token) else { return nil }
                cursor = value
            } else {
                guard !page.hasMore else { return nil }
                cursor = nil
            }
        } else {
            guard page.paging == nil, page.scannedCount == nil, page.nextCursor == nil else { return nil }
            cursor = nil
        }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var messages: [DocumentRelayArchiveMessage] = []
        for message in page.messages {
            guard message.date.utf8.count <= 64,
                  let timestamp = (fractional.date(from: message.date) ?? iso.date(from: message.date))?.timeIntervalSince1970,
                  let date = Int32(exactly: timestamp.rounded(.towardZero)) else { return nil }
            messages.append(.init(messageId: message.messageId, text: message.text, senderId: message.senderId, date: date, outgoing: message.outgoing, media: message.media, mediaUnsupported: message.mediaUnsupported, metadata: message.metadata))
        }
        return DocumentRelayArchiveWire.encode(.init(messages: messages, hasMore: page.hasMore, nextOffset: page.nextOffset, paginationVersion: page.paginationVersion, nextCursor: cursor, scannedCount: page.scannedCount))
    }
}
