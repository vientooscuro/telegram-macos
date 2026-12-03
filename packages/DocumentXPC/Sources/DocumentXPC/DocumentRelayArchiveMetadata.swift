import Foundation

public struct DocumentRelayArchiveMetadata: Codable, Equatable {
    public struct Entity: Codable, Equatable {
        public let type: String
        public let offset: Int
        public let length: Int
        public let url: String?
        public let language: String?
        public let userId: Int64?
        public let documentId: Int64?
        public let collapsed: Bool?
    }

    public struct Peer: Codable, Equatable {
        public let kind: String
        public let id: Int64

        var isValid: Bool { ["user", "group", "channel"].contains(kind) && id > 0 && id <= 0x00ff_ffff_ffff_ffff }
    }

    public struct Forward: Codable, Equatable {
        public let date: Int32
        public let sourcePeer: Peer?
        public let authorPeer: Peer?
        public let sourceMessageId: Int32?
        public let signature: String?
    }

    public let v: Int
    public let threadId: Int64?
    public let replyToMessageId: Int32?
    public let groupedId: Int64?
    public let incomplete: Bool?
    public let entities: [Entity]?
    public let forward: Forward?

    public static let incompletePlaceholder = DocumentRelayArchiveMetadata(v: 1, threadId: nil, replyToMessageId: nil, groupedId: nil, incomplete: true, entities: nil, forward: nil)

    public func isValid(for text: String) -> Bool {
        guard v == 1, threadId.map({ $0 > 0 }) ?? true,
              replyToMessageId.map({ $0 > 0 }) ?? true,
              groupedId.map({ $0 != 0 }) ?? true,
              (entities?.count ?? 0) <= 100 else { return false }
        if let forward {
            guard forward.date > 0, forward.sourcePeer?.isValid ?? true,
                  forward.authorPeer?.isValid ?? true,
                  forward.sourceMessageId.map({ $0 > 0 && forward.sourcePeer != nil }) ?? true,
                  (forward.signature?.utf8.count ?? 0) <= 256 else { return false }
        }
        let allowed = Set(["mention", "hashtag", "bot_command", "url", "email", "phone", "bank_card", "bold", "italic", "underline", "strikethrough", "code", "pre", "text_url", "mention_name", "spoiler", "custom_emoji", "blockquote"])
        let units = Array(text.utf16)
        func isBoundary(_ offset: Int) -> Bool {
            guard offset > 0 && offset < units.count else { return true }
            return !(0xdc00...0xdfff).contains(units[offset]) || !(0xd800...0xdbff).contains(units[offset - 1])
        }
        for entity in entities ?? [] {
            guard allowed.contains(entity.type), entity.offset >= 0, entity.length > 0,
                  entity.offset <= text.utf16.count, entity.length <= text.utf16.count - entity.offset,
                  isBoundary(entity.offset), isBoundary(entity.offset + entity.length),
                  (entity.url?.utf8.count ?? 0) <= 2048, (entity.language?.utf8.count ?? 0) <= 64 else { return false }
            switch entity.type {
            case "text_url": guard let url = entity.url, !url.isEmpty else { return false }
            case "mention_name": guard let id = entity.userId, id > 0, id <= 0x00ff_ffff_ffff_ffff else { return false }
            case "custom_emoji": guard let id = entity.documentId, id > 0 else { return false }
            default: break
            }
            guard (entity.type == "text_url" || entity.url == nil),
                  (entity.type == "pre" || entity.language == nil),
                  (entity.type == "mention_name" || entity.userId == nil),
                  (entity.type == "custom_emoji" || entity.documentId == nil),
                  (entity.type == "blockquote" || entity.collapsed == nil) else { return false }
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let encoded = try? encoder.encode(self), let text = String(data: encoded, encoding: .utf8) else { return false }
        return text.replacingOccurrences(of: "\\/", with: "/").utf8.count <= 4096
    }
}
