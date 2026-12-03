import Foundation
import TelegramCore

struct DeletedCatalogResultSelection {
    private var records: [String: MessageSavingRecord] = [:]

    static func key(_ record: MessageSavingRecord) -> String {
        return "match:\(record.peerId):\(record.namespace):\(record.messageId):\(record.id)"
    }

    mutating func replace(_ values: [MessageSavingRecord]) {
        records = Dictionary(values.map { (Self.key($0), $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func record(for key: String) -> MessageSavingRecord? {
        return records[key]
    }
}

struct DeletedCatalogRestrictionTracker<Id: Hashable> {
    private var baseline: [Id: Bool]

    init(baseline: [Id: Bool]) {
        self.baseline = baseline
    }

    mutating func changed(_ current: [Id: Bool]) -> Bool {
        guard baseline != current else { return false }
        baseline = current
        return true
    }
}
