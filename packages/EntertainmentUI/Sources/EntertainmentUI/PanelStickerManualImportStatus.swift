import Foundation

struct PanelStickerManualImportRecord: Codable, Equatable {
    enum Status: String, Codable {
        case success, partial, failed, truncated, uncertain, modelUnavailable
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
    var defaults = UserDefaults.standard

    func save(_ result: PanelStickerManualImportRecord, account: Int64) {
        guard let data = try? JSONEncoder().encode(result) else { return }
        defaults.set(data, forKey: key(account))
    }

    func load(account: Int64) -> PanelStickerManualImportRecord? {
        guard let data = defaults.data(forKey: key(account)), data.count <= 4096,
              let result = try? JSONDecoder().decode(PanelStickerManualImportRecord.self, from: data),
              result.imported >= 0, result.rejected >= 0, result.unmatched >= 0 else { return nil }
        return result
    }

    private func key(_ account: Int64) -> String {
        "sticker-manual-import-result.\(account)"
    }
}
