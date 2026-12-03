import Foundation

struct LocalMessageBookmark: Codable, Equatable {
    struct ID: Codable, Hashable {
        let peerId: Int64
        let namespace: Int32
        let messageId: Int32

        init(peerId: Int64, namespace: Int32, messageId: Int32) {
            self.peerId = peerId
            self.namespace = namespace
            self.messageId = messageId
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            peerId = try values.decode(Int64.self, forKey: .peerId)
            namespace = try values.decode(Int32.self, forKey: .namespace)
            messageId = try values.decode(Int32.self, forKey: .messageId)
        }

        var rowId: String { "\(peerId)_\(namespace)_\(messageId)" }
    }

    struct Snapshot: Codable, Equatable {
        let chatTitle: String
        let snippet: String
        let messageDate: Int32

        init(chatTitle: String, text: String, messageDate: Int32) {
            self.chatTitle = chatTitle
            self.snippet = String(text.prefix(120))
            self.messageDate = messageDate
        }

        fileprivate init(chatTitle: String, snippet: String, messageDate: Int32) {
            self.chatTitle = chatTitle
            self.snippet = snippet
            self.messageDate = messageDate
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(chatTitle: try values.decode(String.self, forKey: .chatTitle), snippet: try values.decode(String.self, forKey: .snippet), messageDate: try values.decode(Int32.self, forKey: .messageDate))
        }
    }

    fileprivate enum Format: Equatable { case mac, ios }
    private enum CodingKeys: String, CodingKey {
        case id, threadId, tags, snapshot, createdAt, peerId, messageNamespace, messageId, chatTitle, snippet, messageDate
    }

    let id: ID
    let threadId: Int64?
    let tags: [String]
    let snapshot: Snapshot?
    let createdAt: Int32?
    fileprivate let format: Format

    init(id: ID, threadId: Int64?, tags: [String], snapshot: Snapshot? = nil) {
        self.init(id: id, threadId: threadId, tags: tags, snapshot: snapshot, createdAt: nil, format: .mac)
    }

    private init(id: ID, threadId: Int64?, tags: [String], snapshot: Snapshot?, createdAt: Int32?, format: Format) {
        self.id = id
        self.threadId = threadId
        self.tags = tags
        self.snapshot = snapshot
        self.createdAt = createdAt
        self.format = format
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.id) {
            id = try values.decode(ID.self, forKey: .id)
            threadId = try values.decodeIfPresent(Int64.self, forKey: .threadId)
            tags = try values.decode([String].self, forKey: .tags)
            snapshot = try values.decodeIfPresent(Snapshot.self, forKey: .snapshot)
            createdAt = try values.decodeIfPresent(Int32.self, forKey: .createdAt)
            format = .mac
        } else {
            id = ID(peerId: try values.decode(Int64.self, forKey: .peerId), namespace: try values.decode(Int32.self, forKey: .messageNamespace), messageId: try values.decode(Int32.self, forKey: .messageId))
            threadId = try values.decodeIfPresent(Int64.self, forKey: .threadId)
            tags = try values.decode([String].self, forKey: .tags)
            snapshot = Snapshot(chatTitle: try values.decode(String.self, forKey: .chatTitle), snippet: try values.decode(String.self, forKey: .snippet), messageDate: try values.decode(Int32.self, forKey: .messageDate))
            createdAt = try values.decode(Int32.self, forKey: .createdAt)
            format = .ios
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch format {
        case .mac:
            try values.encode(id, forKey: .id)
            try values.encodeIfPresent(threadId, forKey: .threadId)
            try values.encode(tags, forKey: .tags)
            try values.encodeIfPresent(snapshot, forKey: .snapshot)
            try values.encodeIfPresent(createdAt, forKey: .createdAt)
        case .ios:
            guard let snapshot, let createdAt else {
                throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Incomplete iOS bookmark"))
            }
            try values.encode(id.peerId, forKey: .peerId)
            try values.encodeIfPresent(threadId, forKey: .threadId)
            try values.encode(id.namespace, forKey: .messageNamespace)
            try values.encode(id.messageId, forKey: .messageId)
            try values.encode(snapshot.chatTitle, forKey: .chatTitle)
            try values.encode(snapshot.snippet, forKey: .snippet)
            try values.encode(tags, forKey: .tags)
            try values.encode(snapshot.messageDate, forKey: .messageDate)
            try values.encode(createdAt, forKey: .createdAt)
        }
    }

    fileprivate func convertedToIOS(createdAt: Int32) -> LocalMessageBookmark? {
        guard snapshot != nil else { return nil }
        return LocalMessageBookmark(id: id, threadId: threadId, tags: tags, snapshot: snapshot, createdAt: createdAt, format: .ios)
    }

    func preserving(_ existing: LocalMessageBookmark?) -> LocalMessageBookmark {
        guard let existing else { return self }
        return LocalMessageBookmark(id: id, threadId: threadId ?? existing.threadId, tags: tags, snapshot: snapshot ?? existing.snapshot, createdAt: existing.createdAt, format: existing.format)
    }
}

struct LocalMessageBookmarks: Codable, Equatable {
    private enum CodingKeys: String, CodingKey { case items }
    private(set) var items: [LocalMessageBookmark] = []
    private var emptyFormat: LocalMessageBookmark.Format = .mac

    init() {}

    mutating func preferIOSForEmpty() {
        if items.isEmpty { emptyFormat = .ios }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([LocalMessageBookmark].self, forKey: .items)
        if let format = items.first?.format, items.contains(where: { $0.format != format }) {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Mixed bookmark formats"))
        }
    }

    @discardableResult
    mutating func upsert(_ bookmark: LocalMessageBookmark, now: Date = Date()) -> Bool {
        let existing = items.first(where: { $0.id == bookmark.id })
        var updated = bookmark.preserving(existing)
        if existing == nil, items.first?.format == .ios || (items.isEmpty && emptyFormat == .ios) {
            let seconds = now.timeIntervalSince1970
            guard seconds.isFinite, seconds >= Double(Int32.min), seconds <= Double(Int32.max),
                  let compatible = bookmark.convertedToIOS(createdAt: Int32(seconds)) else { return false }
            updated = compatible
        }
        remove(bookmark.id)
        items.insert(updated, at: 0)
        return true
    }

    mutating func remove(_ id: LocalMessageBookmark.ID) {
        items.removeAll { $0.id == id }
    }

    static func tags(in text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: CharacterSet(charactersIn: ",;，；\n")).compactMap { value in
            let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return !tag.isEmpty && seen.insert(tag).inserted ? tag : nil
        }
    }
}

struct ForkMessageBookmark: Codable {
    let peerId: Int64
    let threadId: Int64?
    let messageNamespace: Int32
    let messageId: Int32
    let chatTitle: String
    let snippet: String
    let tags: [String]
    let messageDate: Int32
    let createdAt: Int32

    init(peerId: Int64, threadId: Int64?, messageNamespace: Int32, messageId: Int32, chatTitle: String, snippet: String, tags: [String], messageDate: Int32, createdAt: Int32) {
        self.peerId = peerId
        self.threadId = threadId
        self.messageNamespace = messageNamespace
        self.messageId = messageId
        self.chatTitle = chatTitle
        self.snippet = snippet
        self.tags = tags
        self.messageDate = messageDate
        self.createdAt = createdAt
    }

    init?(_ bookmark: LocalMessageBookmark) {
        guard let snapshot = bookmark.snapshot, let createdAt = bookmark.createdAt else { return nil }
        peerId = bookmark.id.peerId
        threadId = bookmark.threadId
        messageNamespace = bookmark.id.namespace
        messageId = bookmark.id.messageId
        chatTitle = snapshot.chatTitle
        snippet = snapshot.snippet
        tags = bookmark.tags
        messageDate = snapshot.messageDate
        self.createdAt = createdAt
    }
}

struct ForkMessageBookmarks: Codable {
    let items: [ForkMessageBookmark]

    init(items: [ForkMessageBookmark]) { self.items = items }

    init?(_ bookmarks: LocalMessageBookmarks) {
        let converted = bookmarks.items.compactMap(ForkMessageBookmark.init)
        guard converted.count == bookmarks.items.count else { return nil }
        items = converted
    }
}
