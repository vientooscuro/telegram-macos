import Foundation

struct PanelStickerManualImportRecord: Codable, Equatable {
    enum Status: String, Codable {
        case running, interrupted, success, partial, failed, truncated, uncertain, modelUnavailable
    }

    let status: Status
    let imported: Int
    let rejected: Int
    let unmatched: Int

    static func make(imported: Int, rejected: Int, unmatched: Int, completed: Bool, truncated: Bool, uncertain: Bool, cancelled: Bool, modelUnavailable: Bool) -> Self {
        let status: Status
        if truncated { status = .truncated }
        else if uncertain { status = .uncertain }
        else if modelUnavailable { status = .modelUnavailable }
        else if completed { status = .success }
        else if imported > 0 || cancelled { status = .partial }
        else { status = .failed }
        return Self(status: status, imported: imported, rejected: rejected, unmatched: unmatched)
    }
}

struct PanelStickerManualImportStore {
    private struct Entry: Codable {
        let operation: String
        let session: String
        let result: PanelStickerManualImportRecord
    }

    private static let queue = DispatchQueue(label: "PanelStickerManualImportStore")
    private static let processSession = UUID().uuidString
    var defaults = UserDefaults.standard
    var session = processSession

    func begin(scope: String) -> String {
        let operation = UUID().uuidString
        let entry = Entry(operation: operation, session: session, result: .init(status: .running, imported: 0, rejected: 0, unmatched: 0))
        Self.queue.sync { write(entry, scope: scope) }
        return operation
    }

    func complete(_ result: PanelStickerManualImportRecord, scope: String, operation: String) -> Bool {
        Self.queue.sync {
            guard let entry = read(scope: scope), entry.operation == operation, entry.session == session, entry.result.status == .running else { return false }
            write(Entry(operation: operation, session: session, result: result), scope: scope)
            return true
        }
    }

    func load(scope: String) -> PanelStickerManualImportRecord? {
        Self.queue.sync {
            guard let entry = read(scope: scope) else { return nil }
            if entry.result.status == .running && entry.session != session {
                return .init(status: .interrupted, imported: 0, rejected: 0, unmatched: 0)
            }
            return entry.result
        }
    }

    func isCurrent(scope: String, operation: String) -> Bool {
        Self.queue.sync { read(scope: scope).map { $0.operation == operation && $0.session == session && $0.result.status != .running } ?? false }
    }

    static func shouldNotify(completed: Bool, origin: Int64, active: Int64?) -> Bool {
        completed && origin == active
    }

    private func write(_ entry: Entry, scope: String) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        defaults.set(data, forKey: key(scope))
        defaults.synchronize()
    }

    private func read(scope: String) -> Entry? {
        guard let data = defaults.data(forKey: key(scope)), data.count <= 4096,
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.result.imported >= 0, entry.result.rejected >= 0, entry.result.unmatched >= 0 else { return nil }
        return entry
    }

    private func key(_ scope: String) -> String {
        "sticker-manual-import-result.v2." + Data(scope.utf8).base64EncodedString()
    }
}
