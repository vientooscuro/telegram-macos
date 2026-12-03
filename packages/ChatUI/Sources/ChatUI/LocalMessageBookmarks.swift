import Foundation

struct LocalMessageBookmark: Codable, Equatable {
    struct ID: Codable, Hashable {
        let peerId: Int64
        let namespace: Int32
        let messageId: Int32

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
    }

    let id: ID
    let threadId: Int64?
    let tags: [String]
    let snapshot: Snapshot?

    init(id: ID, threadId: Int64?, tags: [String], snapshot: Snapshot? = nil) {
        self.id = id
        self.threadId = threadId
        self.tags = tags
        self.snapshot = snapshot
    }
}

struct LocalMessageBookmarks: Codable, Equatable {
    private(set) var items: [LocalMessageBookmark] = []

    mutating func upsert(_ bookmark: LocalMessageBookmark) {
        let snapshot = bookmark.snapshot ?? items.first(where: { $0.id == bookmark.id })?.snapshot
        remove(bookmark.id)
        items.insert(.init(id: bookmark.id, threadId: bookmark.threadId, tags: bookmark.tags, snapshot: snapshot), at: 0)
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
