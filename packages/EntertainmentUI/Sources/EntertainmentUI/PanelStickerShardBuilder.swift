import DocumentXPC
import Foundation
import StickerSemanticIndex

enum PanelStickerShardBuilder {
    static func partition(_ index: DocumentStickerIndex) throws -> [Int: Data] {
        try partition(index, updates: [], dimension: Int(index.dimension), modelRevision: Int(index.modelRevision))
    }

    static func partition(_ index: DocumentStickerIndex?, updates: [PanelStickerIndexUpdate], dimension: Int, modelRevision: Int) throws -> [Int: Data] {
        guard updates.count <= PanelStickerIndexBuilder.maximumBatchSize else { throw PanelStickerIndexBuilderError.invalidRecord }
        if let index {
            guard index.isValid else { throw PanelStickerIndexBuilderError.invalidIndex }
            guard Int(index.dimension) == dimension, Int(index.modelRevision) == modelRevision else { throw PanelStickerIndexBuilderError.incompatibleModel }
        }
        var builders: [Int: PanelStickerIndexBuilder] = [:]
        var ids = Set<StickerRankFileId>()
        for record in index?.records ?? [] {
            let position = DocumentStickerShardWire.position(namespace: record.fileId.namespace, id: record.fileId.id)
            var builder = try builders[position] ?? PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: nil)
            guard let index else { throw PanelStickerIndexBuilderError.invalidIndex }
            try builder.restore(record, primary: PanelStickerIndexBuilder.vector(row: record.primaryRow, index: index), english: PanelStickerIndexBuilder.vector(row: record.englishRow, index: index))
            ids.insert(StickerRankFileId(namespace: record.fileId.namespace, id: record.fileId.id))
            builders[position] = builder
        }
        for update in updates {
            ids.insert(update.id)
            guard ids.count <= 12000 else { throw PanelStickerIndexBuilderError.indexTooLarge }
            let position = DocumentStickerShardWire.position(namespace: update.id.namespace, id: update.id.id)
            var builder = try builders[position] ?? PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: nil)
            try builder.upsert(id: update.id, description: update.description, timestamp: update.timestamp, primary: update.primary, english: update.english, primaryLanguage: update.primaryLanguage)
            builders[position] = builder
        }
        return try builders.mapValues { builder in
            let snapshot = try builder.snapshot()
            guard let wire = DocumentStickerIndexWire.request(metadata: snapshot.metadata, vectors: snapshot.vectors) else { throw PanelStickerIndexBuilderError.indexTooLarge }
            return wire
        }
    }

    static func update(shards: [DocumentStickerIndex?], updates: [PanelStickerIndexUpdate], dimension: Int, modelRevision: Int) throws -> [Int: Data] {
        guard shards.count == DocumentStickerShardWire.shardCount, !updates.isEmpty,
              updates.count <= PanelStickerIndexBuilder.maximumBatchSize else { throw PanelStickerIndexBuilderError.invalidRecord }
        let existing = shards.compactMap { $0 }
        guard existing.allSatisfy({ Int($0.dimension) == dimension && Int($0.modelRevision) == modelRevision }) else { throw PanelStickerIndexBuilderError.incompatibleModel }
        var ids = Set(existing.flatMap { $0.records.map { StickerRankFileId(namespace: $0.fileId.namespace, id: $0.fileId.id) } })
        for update in updates {
            ids.insert(update.id)
            guard ids.count <= 12000 else { throw PanelStickerIndexBuilderError.indexTooLarge }
        }
        var builders: [Int: PanelStickerIndexBuilder] = [:]
        for update in updates {
            let position = DocumentStickerShardWire.position(namespace: update.id.namespace, id: update.id.id)
            var builder = try builders[position] ?? PanelStickerIndexBuilder(dimension: dimension, modelRevision: modelRevision, existing: shards[position])
            try builder.upsert(id: update.id, description: update.description, timestamp: update.timestamp, primary: update.primary, english: update.english, primaryLanguage: update.primaryLanguage)
            builders[position] = builder
        }
        return try builders.mapValues { builder in
            let snapshot = try builder.snapshot()
            guard let wire = DocumentStickerIndexWire.request(metadata: snapshot.metadata, vectors: snapshot.vectors) else { throw PanelStickerIndexBuilderError.indexTooLarge }
            return wire
        }
    }
}
