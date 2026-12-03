import Foundation

public struct DocumentStickerIndex: Codable {
    public struct Record: Codable {
        public struct FileID: Codable, Hashable {
            public let namespace: Int32
            public let id: Int64
        }

        public let fileId: FileID
        public let captionPrimary: String
        public let captionEnglish: String
        public let tags: [String]
        public let hasText: Bool?
        public let primaryLanguage: String?
        public let revision: Int32
        public let timestamp: Int32?
        public let primaryRow: Int32
        public let englishRow: Int32

        public init(copying value: Record, primaryRow: Int32, englishRow: Int32) {
            fileId = value.fileId
            captionPrimary = value.captionPrimary
            captionEnglish = value.captionEnglish
            tags = value.tags
            hasText = value.hasText
            primaryLanguage = value.primaryLanguage
            revision = value.revision
            timestamp = value.timestamp
            self.primaryRow = primaryRow
            self.englishRow = englishRow
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            fileId = try values.decode(FileID.self, forKey: .fileId)
            captionPrimary = try values.decode(String.self, forKey: .captionPrimary)
            captionEnglish = try values.decode(String.self, forKey: .captionEnglish)
            tags = try values.decode([String].self, forKey: .tags)
            hasText = try? values.decode(Bool.self, forKey: .hasText)
            if let language = try? values.decode(String.self, forKey: .primaryLanguage),
               !language.isEmpty, language.utf8.count <= 64,
               language.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) {
                primaryLanguage = language
            } else {
                primaryLanguage = nil
            }
            revision = try values.decode(Int32.self, forKey: .revision)
            timestamp = try? values.decode(Int32.self, forKey: .timestamp)
            primaryRow = try values.decode(Int32.self, forKey: .primaryRow)
            englishRow = try values.decode(Int32.self, forKey: .englishRow)
        }
    }

    public let dimension: Int32
    public let modelRevision: Int32
    public let rowCount: Int32
    public let records: [Record]
    public let vectors: Data

    public init(dimension: Int32, modelRevision: Int32, rowCount: Int32, records: [Record], vectors: Data) {
        self.dimension = dimension
        self.modelRevision = modelRevision
        self.rowCount = rowCount
        self.records = records
        self.vectors = vectors
    }

    public var isValid: Bool {
        guard (0...2048).contains(dimension), modelRevision >= 0,
              (0...24000).contains(rowCount), records.count <= 12000,
              (dimension == 0) == (modelRevision == 0), dimension > 0 || rowCount == 0,
              vectors.count == Int(rowCount) * Int(dimension) * MemoryLayout<Float>.size else { return false }
        var ids = Set<Record.FileID>()
        return records.allSatisfy { record in
            ids.insert(record.fileId).inserted && record.revision > 0 &&
            record.captionPrimary.utf16.prefix(4097).count <= 4096 && record.captionEnglish.utf16.prefix(4097).count <= 4096 &&
            record.tags.count <= 192 && record.tags.allSatisfy { $0.utf16.prefix(8193).count <= 8192 } &&
            (-1..<rowCount).contains(record.primaryRow) && (-1..<rowCount).contains(record.englishRow)
        }
    }
}

public enum DocumentStickerIndexWire {
    public static let maximumMetadataBytes = 24 * 1024 * 1024

    public static func request(metadata: Data, vectors: Data) -> Data? {
        guard !metadata.isEmpty, metadata.count <= maximumMetadataBytes,
              vectors.count <= DocumentLimits.maximumInputBytes - metadata.count - 4 else { return nil }
        var size = UInt32(metadata.count).littleEndian
        var data = withUnsafeBytes(of: &size) { Data($0) }
        data.append(metadata)
        data.append(vectors)
        return data
    }

    public static func parts(_ data: Data) -> (metadata: Data, vectors: Data)? {
        guard (5...DocumentLimits.maximumInputBytes).contains(data.count) else { return nil }
        var size: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &size) { data.copyBytes(to: $0, from: 0..<4) }
        let count = Int(UInt32(littleEndian: size))
        guard count > 0, count <= maximumMetadataBytes, count <= data.count - 4 else { return nil }
        return (data.subdata(in: 4..<(4 + count)), data.subdata(in: (4 + count)..<data.count))
    }
}

public extension DocumentClient {
    @discardableResult
    func parseStickerIndex(metadata: Data, vectors: Data, completion: @escaping (DocumentStickerIndex?) -> Void) -> DocumentCancellation? {
        guard let request = DocumentStickerIndexWire.request(metadata: metadata, vectors: vectors) else {
            completion(nil)
            return nil
        }
        return parseNativeValue(data: request, kind: .stickerIndex, decode: { data in
            guard let index = DocumentWire.decode(DocumentStickerIndex.self, data: data), index.isValid else { return nil }
            return index
        }, completion: completion)
    }
}
