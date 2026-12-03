import StickerSemanticIndex

struct PanelStickerPageMutationPlan {
    let byPage: [Int: [PanelStickerIndexUpdate]]
    let initial: [PanelStickerIndexUpdate]

    init(catalog: PanelStickerPageCatalog, updates: [PanelStickerIndexUpdate]) throws {
        _ = try catalog.pagesToUpdate(updates, includeLast: false)
        var unique: [StickerRankFileId: PanelStickerIndexUpdate] = [:]
        for update in updates { unique[update.id] = update }
        var grouped: [Int: [PanelStickerIndexUpdate]] = [:]
        var initial: [PanelStickerIndexUpdate] = []
        for id in unique.keys.sorted(by: { $0.namespace == $1.namespace ? $0.id < $1.id : $0.namespace < $1.namespace }) {
            guard let update = unique[id] else { continue }
            if let position = catalog.page(for: id) ?? (catalog.pages.isEmpty ? nil : catalog.pages.count - 1) {
                grouped[position, default: []].append(update)
            } else {
                initial.append(update)
            }
        }
        byPage = grouped
        self.initial = initial
    }
}
