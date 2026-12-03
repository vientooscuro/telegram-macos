import DocumentXPC
import Foundation
import StickerSemanticIndex

enum PanelStickerPageUpdates {
    enum Page {
        case existing(Int)
        case data(Data)
    }

    static func forEachPage(indexes: [DocumentStickerIndex], updates: [PanelStickerIndexUpdate], dimension: Int, modelRevision: Int, consume: (Page) throws -> Void) throws {
        guard !updates.isEmpty, updates.count <= PanelStickerIndexBuilder.maximumBatchSize else { throw PanelStickerIndexBuilderError.invalidRecord }
        guard indexes.allSatisfy({ $0.isValid && Int($0.dimension) == dimension && Int($0.modelRevision) == modelRevision }) else { throw PanelStickerIndexBuilderError.incompatibleModel }
        var pending: [StickerRankFileId: PanelStickerIndexUpdate] = [:]
        for update in updates { pending[update.id] = update }
        var ids = Set<StickerRankFileId>()
        for index in indexes {
            for record in index.records {
                guard ids.insert(StickerRankFileId(namespace: record.fileId.namespace, id: record.fileId.id)).inserted else { throw PanelStickerIndexBuilderError.invalidIndex }
            }
        }
        ids.formUnion(pending.keys)
        guard ids.count <= DocumentStickerPageLimits.maximumRecords else { throw PanelStickerIndexBuilderError.indexTooLarge }
        let replaced = Set(pending.keys)
        var carryPosition: Int?
        var carrySize = 0
        if let last = indexes.last, !last.records.contains(where: { replaced.contains(StickerRankFileId(namespace: $0.fileId.namespace, id: $0.fileId.id)) }) {
            for record in last.records {
                let vectors = (record.primaryRow >= 0 ? 1 : 0) + (record.englishRow >= 0 ? 1 : 0)
                carrySize += try JSONEncoder().encode(record).count + vectors * dimension * MemoryLayout<Float>.size + 64
            }
            if carrySize < PanelStickerPagePartition.targetBytes { carryPosition = indexes.count - 1 }
        }
        for (position, index) in indexes.enumerated() {
            if position == carryPosition { continue }
            if index.records.contains(where: { replaced.contains(StickerRankFileId(namespace: $0.fileId.namespace, id: $0.fileId.id)) }) {
                try PanelStickerPagePartition.forEachPage(index, excluding: replaced) { try consume(.data($0)) }
            } else {
                try consume(.existing(position))
            }
        }
        var builder = try PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: carryPosition.map { indexes[$0] })
        var pageSize = carryPosition == nil ? 0 : carrySize
        var count = carryPosition.map { indexes[$0].records.count } ?? 0
        func emit(_ builder: PanelStickerIndexBuilder) throws {
            let snapshot = try builder.snapshot()
            guard let wire = DocumentStickerIndexWire.request(metadata: snapshot.metadata, vectors: snapshot.vectors), wire.count <= DocumentStickerPageLimits.maximumBytes else { throw PanelStickerIndexBuilderError.indexTooLarge }
            try consume(.data(wire))
        }
        for id in pending.keys.sorted(by: { $0.namespace == $1.namespace ? $0.id < $1.id : $0.namespace < $1.namespace }) {
            guard let update = pending[id] else { continue }
            let record = StickerIndexRecord(fileId: update.id, captionPrimary: update.description.captionPrimary, captionEnglish: update.description.captionEnglish, tags: update.description.tags, hasText: update.description.hasText, revision: StickerIndexRevision.current, timestamp: update.timestamp)
            let vectors = (update.primary == nil ? 0 : 1) + (update.english == nil ? 0 : 1)
            let size = try JSONEncoder().encode(record).count + vectors * dimension * MemoryLayout<Float>.size + 128
            if count > 0 && pageSize + size > PanelStickerPagePartition.targetBytes {
                try emit(builder)
                builder = try PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: nil)
                pageSize = 0
                count = 0
            }
            try builder.upsert(id: update.id, description: update.description, timestamp: update.timestamp, primary: update.primary, english: update.english, primaryLanguage: update.primaryLanguage)
            pageSize += size
            count += 1
        }
        if count > 0 { try emit(builder) }
    }
}
