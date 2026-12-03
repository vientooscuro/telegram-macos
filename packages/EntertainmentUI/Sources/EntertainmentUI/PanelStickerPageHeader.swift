import DocumentXPC

struct PanelStickerPageHeader {
    struct Record: Equatable {
        let fileId: DocumentStickerIndex.Record.FileID
        let revision: Int32
        let primaryLanguage: String?
    }

    let dimension: Int32
    let modelRevision: Int32
    let records: [Record]

    init(_ index: DocumentStickerIndex) {
        dimension = index.dimension
        modelRevision = index.modelRevision
        records = index.records.map { Record(fileId: $0.fileId, revision: $0.revision, primaryLanguage: $0.primaryLanguage) }
    }
}
