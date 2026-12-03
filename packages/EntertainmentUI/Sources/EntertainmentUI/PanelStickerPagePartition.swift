import DocumentXPC
import Foundation
import StickerSemanticIndex

enum PanelStickerPagePartition {
    static let targetBytes = 1024 * 1024

    static func forEachPage(_ index: DocumentStickerIndex, excluding: Set<StickerRankFileId> = [], _ consume: (Data) throws -> Void) throws {
        guard index.isValid else { throw PanelStickerIndexBuilderError.invalidIndex }
        let dimension = Int(index.dimension)
        let modelRevision = Int(index.modelRevision)
        var builder = try PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: nil)
        var estimatedBytes = 0
        var pageCount = 0
        for record in index.records.sorted(by: {
            $0.fileId.namespace == $1.fileId.namespace ? $0.fileId.id < $1.fileId.id : $0.fileId.namespace < $1.fileId.namespace
        }) {
            if excluding.contains(StickerRankFileId(namespace: record.fileId.namespace, id: record.fileId.id)) { continue }
            let encodedSize = try JSONEncoder().encode(record).count
            let vectorCount = (record.primaryRow >= 0 ? 1 : 0) + (record.englishRow >= 0 ? 1 : 0)
            let recordSize = encodedSize + vectorCount * dimension * MemoryLayout<Float>.size + 64
            if pageCount > 0 && estimatedBytes + recordSize > targetBytes {
                let snapshot = try builder.snapshot()
                guard let wire = DocumentStickerIndexWire.request(metadata: snapshot.metadata, vectors: snapshot.vectors) else { throw PanelStickerIndexBuilderError.indexTooLarge }
                try consume(wire)
                builder = try PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: nil)
                estimatedBytes = 0
                pageCount = 0
            }
            try builder.restore(record, primary: PanelStickerIndexBuilder.vector(row: record.primaryRow, index: index), english: PanelStickerIndexBuilder.vector(row: record.englishRow, index: index))
            estimatedBytes += recordSize
            pageCount += 1
        }
        if pageCount > 0 {
            let snapshot = try builder.snapshot()
            guard let wire = DocumentStickerIndexWire.request(metadata: snapshot.metadata, vectors: snapshot.vectors) else { throw PanelStickerIndexBuilderError.indexTooLarge }
            try consume(wire)
        }
    }
}
