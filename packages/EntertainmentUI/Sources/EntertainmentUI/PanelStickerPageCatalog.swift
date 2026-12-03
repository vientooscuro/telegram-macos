import DocumentXPC
import StickerSemanticIndex

struct PanelStickerPageCatalog {
    let pages: [PanelStickerPageHeader]
    private let locations: [StickerRankFileId: Int]

    init(pages: [PanelStickerPageHeader]) throws {
        var ids: [StickerRankFileId: Int] = [:]
        var shape: (Int32, Int32)?
        for (position, page) in pages.enumerated() {
            if let shape, shape != (page.dimension, page.modelRevision) { throw PanelStickerIndexBuilderError.incompatibleModel }
            shape = (page.dimension, page.modelRevision)
            for record in page.records {
                let id = StickerRankFileId(namespace: record.fileId.namespace, id: record.fileId.id)
                guard ids[id] == nil, ids.count < DocumentStickerPageLimits.maximumRecords else { throw PanelStickerIndexBuilderError.invalidIndex }
                ids[id] = position
            }
        }
        self.pages = pages
        locations = ids
    }

    func pagesToUpdate(_ updates: [PanelStickerIndexUpdate], includeLast: Bool) throws -> [Int] {
        guard !updates.isEmpty, updates.count <= PanelStickerIndexBuilder.maximumBatchSize else { throw PanelStickerIndexBuilderError.invalidRecord }
        let newIds = Set(updates.lazy.map(\.id).filter { locations[$0] == nil })
        guard newIds.count <= DocumentStickerPageLimits.maximumRecords - locations.count else { throw PanelStickerIndexBuilderError.indexTooLarge }
        var positions = Set(updates.compactMap { locations[$0.id] })
        if includeLast, !pages.isEmpty { positions.insert(pages.count - 1) }
        return positions.sorted()
    }

    func page(for id: StickerRankFileId) -> Int? { locations[id] }
}
