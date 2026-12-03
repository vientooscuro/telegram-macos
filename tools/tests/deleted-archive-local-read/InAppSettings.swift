import TelegramCore
public enum LocalDeletedMessagesJournal {
    public enum StorageError: Error { case unavailable }
    public struct Page {
        public let records: [MessageSavingRecord]
        public let nextCursor: Int64?
        public let through: Int64
        public let databaseId: String
        public init(records: [MessageSavingRecord], nextCursor: Int64?, through: Int64, databaseId: String) {
            self.records = records; self.nextCursor = nextCursor; self.through = through; self.databaseId = databaseId
        }
    }
}
