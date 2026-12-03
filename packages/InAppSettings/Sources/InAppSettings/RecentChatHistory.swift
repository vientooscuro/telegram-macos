import Foundation

public struct RecentChatLocation: Codable, Hashable {
    public let peerId: Int64
    public let threadId: Int64?

    public init(peerId: Int64, threadId: Int64?) {
        self.peerId = peerId
        self.threadId = threadId
    }
}

public struct RecentChatHistory: Codable, Equatable {
    public static let limit = 50
    public private(set) var items: [RecentChatLocation] = []

    public init() {}

    public mutating func record(_ item: RecentChatLocation) {
        guard items.first != item else { return }
        items.removeAll { $0 == item }
        items.insert(item, at: 0)
        if items.count > Self.limit {
            items.removeLast(items.count - Self.limit)
        }
    }

    public mutating func clear() {
        items.removeAll()
    }
}
