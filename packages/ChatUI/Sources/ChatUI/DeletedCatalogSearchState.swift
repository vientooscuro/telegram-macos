import Foundation
import TelegramCore

struct DeletedCatalogResultSelection {
    struct Request {
        fileprivate let generation: UInt64
        let key: String
        let record: MessageSavingRecord
    }

    private var records: [String: MessageSavingRecord] = [:]
    private var generation: UInt64 = 0

    static func key(_ record: MessageSavingRecord) -> String {
        return "match:\(record.peerId):\(record.namespace):\(record.messageId):\(record.id)"
    }

    mutating func replace(_ values: [MessageSavingRecord]) {
        cancel()
        records = Dictionary(values.map { (Self.key($0), $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func record(for key: String) -> MessageSavingRecord? {
        return records[key]
    }

    mutating func begin(_ key: String) -> Request? {
        cancel()
        guard let record = records[key] else { return nil }
        return Request(generation: generation, key: key, record: record)
    }

    func isCurrent(_ request: Request) -> Bool {
        return generation == request.generation && records[request.key] == request.record
    }

    mutating func cancel() {
        generation &+= 1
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

func deletedCatalogRowMatchesSearch(_ query: String, title: String, identifier: String, matchesContent: Bool) -> Bool {
    return query.isEmpty || matchesContent || title.localizedCaseInsensitiveContains(query) || identifier.localizedCaseInsensitiveContains(query)
}
