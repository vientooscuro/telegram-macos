struct BookmarkNavigationToken: Equatable {
    let rowId: String
    let access: UInt64
    let archiveGeneration: UInt64

    var value: String { "\(rowId)|\(access)|\(archiveGeneration)" }

    init(rowId: String, access: UInt64, archiveGeneration: UInt64) {
        self.rowId = rowId
        self.access = access
        self.archiveGeneration = archiveGeneration
    }

    func isCurrent(rowId: String, archiveGeneration: UInt64, permits: (UInt64) -> Bool) -> Bool {
        return self.rowId == rowId && self.archiveGeneration == archiveGeneration && permits(access)
    }

    init?(_ value: String) {
        let parts = value.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, let access = UInt64(parts[1]), let generation = UInt64(parts[2]) else { return nil }
        self.init(rowId: String(parts[0]), access: access, archiveGeneration: generation)
    }
}
