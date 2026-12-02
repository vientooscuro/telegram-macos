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
        }

        let archiveScope: String
        let messages: [Message]
        let hasMore: Bool
        let nextOffset: Int
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayArchiveWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let page = try? decoder.decode(Page.self, from: data),
              page.archiveScope == "account-v1",
              page.messages.count <= DocumentRelayArchiveWire.maximumMessages else { return nil }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var messages: [DocumentRelayArchiveMessage] = []
        for message in page.messages {
            guard message.date.utf8.count <= 64,
                  let timestamp = (fractional.date(from: message.date) ?? iso.date(from: message.date))?.timeIntervalSince1970,
                  let date = Int32(exactly: timestamp.rounded(.towardZero)) else { return nil }
            messages.append(.init(messageId: message.messageId, text: message.text, senderId: message.senderId, date: date, outgoing: message.outgoing))
        }
        return DocumentRelayArchiveWire.encode(.init(messages: messages, hasMore: page.hasMore, nextOffset: page.nextOffset))
    }
}
