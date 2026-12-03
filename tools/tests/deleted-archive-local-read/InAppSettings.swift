import TelegramCore
public enum LocalDeletedMessagesJournal {
    public enum StorageError: Error { case unavailable }
    public struct DisplayCursor: Equatable {
        public let date: Int32
        public let message: Int32
        public let namespace: Int32
        public let sequence: Int64
        public init(date: Int32, message: Int32, namespace: Int32, sequence: Int64) {
            self.date = date; self.message = message; self.namespace = namespace; self.sequence = sequence
        }
    }
    public struct DisplayPage {
        public let records: [MessageSavingRecord]
        public let nextCursor: DisplayCursor?
        public let through: Int64
        public let databaseId: String
        public init(records: [MessageSavingRecord], nextCursor: DisplayCursor?, through: Int64, databaseId: String) {
            self.records = records; self.nextCursor = nextCursor; self.through = through; self.databaseId = databaseId
        }
    }
}
