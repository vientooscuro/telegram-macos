import DocumentXPC
import Foundation
import StickerSemanticIndex

enum PanelStickerReembeddingError: Error {
    case incompleteMetadata
    case modelNotReady
    case modelChanged
    case incomplete
}

struct PanelStickerIndexReembedding {
    private let pages: [PanelStickerPageHeader]
    private var records: [DocumentStickerIndex.Record] = []
    private var page = 0
    private var offset = 0
    private let dimension: Int
    private let revision: Int
    private var builder: PanelStickerIndexBuilder
    private let scratch: PanelStickerReembeddingScratch
    private var pageSize = 0
    private var pageCount = 0
    private(set) var completed = 0

    init(index: DocumentStickerIndex, dimension: Int, revision: Int) throws {
        guard index.isValid else { throw PanelStickerReembeddingError.modelNotReady }
        try self.init(indexes: [PanelStickerPageHeader(index)], dimension: dimension, revision: revision)
        try load(index, at: 0)
    }

    init(indexes: [PanelStickerPageHeader], dimension: Int, revision: Int) throws {
        guard dimension > 0, revision > 0 else { throw PanelStickerReembeddingError.modelNotReady }
        guard indexes.reduce(0, { $0 + $1.records.count }) <= 12000 else { throw PanelStickerIndexBuilderError.indexTooLarge }
        pages = indexes
        self.dimension = dimension
        self.revision = revision
        builder = try PanelStickerIndexBuilder(dimension: dimension, modelRevision: revision, existing: nil)
        scratch = try PanelStickerReembeddingScratch()
    }

    var isComplete: Bool { page == pages.count }
    var total: Int { pages.reduce(0, { $0 + $1.records.count }) }
    var needsPage: Int? { page < pages.count && records.isEmpty ? page : nil }

    mutating func load(_ index: DocumentStickerIndex, at position: Int) throws {
        guard needsPage == position, index.isValid else { throw PanelStickerReembeddingError.incompleteMetadata }
        let header = PanelStickerPageHeader(index)
        guard header.dimension == pages[position].dimension, header.modelRevision == pages[position].modelRevision,
              header.records == pages[position].records else { throw PanelStickerReembeddingError.incompleteMetadata }
        records = index.records
        offset = 0
        if records.isEmpty { page += 1 }
    }

    mutating func advance(maximum: Int, modelDimension: () -> Int, modelRevision: () -> Int, embed: (String, StickerScript) -> [Float]?) throws {
        guard maximum > 0 else { return }
        let end = min(records.count, offset + maximum)
        while offset < end {
            let value = records[offset]
            let tags = value.tags.joined(separator: " ")
            var primary: [Float]?
            if !value.captionPrimary.isEmpty, let script = StickerScript.detect(in: value.captionPrimary) {
                guard let vector = embed(value.captionPrimary + " " + tags, script) else { throw PanelStickerReembeddingError.modelNotReady }
                primary = vector
            }
            var english: [Float]?
            if !value.captionEnglish.isEmpty {
                guard let vector = embed(value.captionEnglish + " " + tags, .latin) else { throw PanelStickerReembeddingError.modelNotReady }
                english = vector
            }
            guard modelDimension() == dimension, modelRevision() == revision else { throw PanelStickerReembeddingError.modelChanged }
            let vectorCount = (primary == nil ? 0 : 1) + (english == nil ? 0 : 1)
            let estimatedSize = try JSONEncoder().encode(value).count + vectorCount * dimension * MemoryLayout<Float>.size + 64
            if pageCount > 0 && pageSize + estimatedSize > 1024 * 1024 { try flushPage() }
            try builder.restore(value, primary: primary, english: english)
            pageSize += estimatedSize
            pageCount += 1
            completed += 1
            offset += 1
        }
        if !records.isEmpty && offset == records.count { records.removeAll(); offset = 0; page += 1 }
    }

    mutating func snapshot() throws -> PanelStickerReembeddingScratch {
        guard isComplete else { throw PanelStickerReembeddingError.incomplete }
        if pageCount > 0 { try flushPage() }
        return scratch
    }

    private mutating func flushPage() throws {
        let value = try builder.snapshot()
        guard let data = DocumentStickerIndexWire.request(metadata: value.metadata, vectors: value.vectors), data.count <= DocumentStickerPageLimits.maximumBytes else { throw PanelStickerIndexBuilderError.indexTooLarge }
        try scratch.append(data)
        builder = try PanelStickerIndexBuilder(dimension: dimension, modelRevision: revision, existing: nil)
        pageSize = 0
        pageCount = 0
    }
}
