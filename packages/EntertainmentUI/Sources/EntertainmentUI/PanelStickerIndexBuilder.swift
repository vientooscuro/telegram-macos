import DocumentXPC
import Foundation
import StickerSemanticIndex

enum PanelStickerIndexBuilderError: Error {
    case invalidIndex
    case incompatibleModel
    case invalidRecord
    case indexTooLarge
    case notReady
    case unreadableCache
    case busy
    case conflict
    case persistenceFailed
    case publicationUncertain
}

struct PanelStickerIndexUpdate {
    let id: StickerRankFileId
    let description: StickerDescription
    let primaryLanguage: String?
    let timestamp: Int32
    let primary: [Float]?
    let english: [Float]?
}

struct PanelStickerIndexBuilder {
    static let maximumBatchSize = 10
    private struct Entry {
        let record: StickerIndexRecord
        let primary: [Float]?
        let english: [Float]?
        let primaryLanguage: String?
        let hasText: Bool?
        let timestamp: Int32?
    }

    private struct EncodedRecord: Encodable {
        let fileId: StickerRankFileId
        let captionPrimary: String
        let captionEnglish: String
        let tags: [String]
        let hasText: Bool?
        let primaryLanguage: String?
        let revision: Int32
        let timestamp: Int32?
        let primaryRow: Int32
        let englishRow: Int32

        init(record: StickerIndexRecord, primaryLanguage: String?, hasText: Bool?, timestamp: Int32?) {
            fileId = record.fileId
            captionPrimary = record.captionPrimary
            captionEnglish = record.captionEnglish
            tags = record.tags
            self.hasText = hasText
            self.primaryLanguage = primaryLanguage
            revision = record.revision
            self.timestamp = timestamp
            primaryRow = record.primaryRow
            englishRow = record.englishRow
        }
    }

    private struct Metadata: Encodable {
        let version: Int32 = 1
        let dimension: Int32
        let modelRevision: Int32
        let rowCount: Int32
        let freeRows: [Int32] = []
        let records: [EncodedRecord]
    }

    private let dimension: Int
    private let modelRevision: Int
    private var entries: [StickerRankFileId: Entry] = [:]

    init(dimension: Int, modelRevision: Int, existing: DocumentStickerIndex?) throws {
        guard (0...2048).contains(dimension), modelRevision >= 0, modelRevision <= Int(Int32.max),
              (dimension == 0) == (modelRevision == 0) else { throw PanelStickerIndexBuilderError.invalidIndex }
        self.dimension = dimension
        self.modelRevision = modelRevision
        guard let existing else { return }
        guard existing.isValid else { throw PanelStickerIndexBuilderError.invalidIndex }
        guard Int(existing.dimension) == dimension, Int(existing.modelRevision) == modelRevision else {
            throw PanelStickerIndexBuilderError.incompatibleModel
        }
        for value in existing.records {
            let id = StickerRankFileId(namespace: value.fileId.namespace, id: value.fileId.id)
            let record = StickerIndexRecord(fileId: id, captionPrimary: value.captionPrimary, captionEnglish: value.captionEnglish, tags: value.tags, hasText: value.hasText ?? false, revision: value.revision, timestamp: value.timestamp ?? 0)
            entries[id] = Entry(record: record, primary: try Self.vector(row: value.primaryRow, index: existing), english: try Self.vector(row: value.englishRow, index: existing), primaryLanguage: value.primaryLanguage, hasText: value.hasText, timestamp: value.timestamp)
        }
    }

    mutating func upsert(id: StickerRankFileId, description: StickerDescription, timestamp: Int32, primary: [Float]?, english: [Float]?, primaryLanguage: String? = nil) throws {
        let record = StickerIndexRecord(fileId: id, captionPrimary: description.captionPrimary, captionEnglish: description.captionEnglish, tags: description.tags, hasText: description.hasText, revision: StickerIndexRevision.current, timestamp: timestamp)
        try upsert(record: record, primary: primary, english: english, primaryLanguage: primaryLanguage)
    }

    mutating func upsert(record: StickerIndexRecord, primary: [Float]?, english: [Float]?, primaryLanguage: String? = nil) throws {
        guard record.revision > 0, record.captionPrimary.utf16.prefix(4097).count <= 4096,
              record.captionEnglish.utf16.prefix(4097).count <= 4096,
              record.tags.count <= 192,
              record.tags.allSatisfy({ $0.utf16.prefix(8193).count <= 8192 }),
              primaryLanguage.map({ !$0.isEmpty && $0.utf8.count <= 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 } }) ?? true,
              Self.accepts(primary, dimension: dimension), Self.accepts(english, dimension: dimension) else {
            throw PanelStickerIndexBuilderError.invalidRecord
        }
        guard entries[record.fileId] != nil || entries.count < 12000 else { throw PanelStickerIndexBuilderError.indexTooLarge }
        entries[record.fileId] = Entry(record: record, primary: primary, english: english, primaryLanguage: primaryLanguage, hasText: record.hasText, timestamp: record.timestamp)
    }

    mutating func restore(_ value: DocumentStickerIndex.Record, primary: [Float]?, english: [Float]?) throws {
        let id = StickerRankFileId(namespace: value.fileId.namespace, id: value.fileId.id)
        let record = StickerIndexRecord(fileId: id, captionPrimary: value.captionPrimary, captionEnglish: value.captionEnglish, tags: value.tags, hasText: value.hasText ?? false, revision: value.revision, timestamp: value.timestamp ?? 0)
        try upsert(record: record, primary: primary, english: english, primaryLanguage: value.primaryLanguage)
        entries[id] = Entry(record: record, primary: primary, english: english, primaryLanguage: value.primaryLanguage, hasText: value.hasText, timestamp: value.timestamp)
    }

    func snapshot() throws -> (metadata: Data, vectors: Data) {
        var records: [EncodedRecord] = []
        var vectors = Data()
        var rowCount: Int32 = 0
        for id in entries.keys.sorted(by: { $0.namespace == $1.namespace ? $0.id < $1.id : $0.namespace < $1.namespace }) {
            guard let entry = entries[id] else { continue }
            var record = entry.record
            record.primaryRow = try Self.append(entry.primary, to: &vectors, rowCount: &rowCount)
            record.englishRow = try Self.append(entry.english, to: &vectors, rowCount: &rowCount)
            records.append(EncodedRecord(record: record, primaryLanguage: entry.primaryLanguage, hasText: entry.hasText, timestamp: entry.timestamp))
        }
        let metadata = try JSONEncoder().encode(Metadata(dimension: Int32(dimension), modelRevision: Int32(modelRevision), rowCount: rowCount, records: records))
        guard DocumentStickerIndexWire.request(metadata: metadata, vectors: vectors) != nil else { throw PanelStickerIndexBuilderError.indexTooLarge }
        return (metadata, vectors)
    }

    private static func accepts(_ vector: [Float]?, dimension: Int) -> Bool {
        guard let vector else { return true }
        return dimension > 0 && vector.count == dimension && vector.allSatisfy(\.isFinite)
    }

    private static func append(_ vector: [Float]?, to data: inout Data, rowCount: inout Int32) throws -> Int32 {
        guard let vector else { return -1 }
        guard rowCount < 24000, vector.count <= (DocumentLimits.maximumInputBytes - data.count) / 4 else { throw PanelStickerIndexBuilderError.indexTooLarge }
        let result = rowCount
        rowCount += 1
        for value in vector {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return result
    }

    static func vector(row: Int32, index: DocumentStickerIndex) throws -> [Float]? {
        guard row >= 0 else { return nil }
        let dimension = Int(index.dimension)
        let offset = Int(row) * dimension * 4
        var result: [Float] = []
        result.reserveCapacity(dimension)
        index.vectors.withUnsafeBytes { bytes in
            for column in 0..<dimension {
                let bits = bytes.loadUnaligned(fromByteOffset: offset + column * 4, as: UInt32.self)
                result.append(Float(bitPattern: UInt32(littleEndian: bits)))
            }
        }
        guard result.allSatisfy(\.isFinite) else { throw PanelStickerIndexBuilderError.invalidIndex }
        return result
    }
}
