import Foundation

public enum DocumentStickerJSONLLimits {
    public static let maximumFileBytes = 24 * 1024 * 1024
    public static let maximumScanBytes = 256 * 1024
    public static let maximumReplyBytes = 512 * 1024
    public static let maximumLineBytes = 128 * 1024
    public static let maximumBatch = 10
}

public struct DocumentStickerJSONLIdentity: Codable, Equatable {
    public let device: UInt64
    public let inode: UInt64
    public let size: Int64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int64
    public let changedSeconds: Int64
    public let changedNanoseconds: Int64

    public init(device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.changedSeconds = changedSeconds
        self.changedNanoseconds = changedNanoseconds
    }
}

public struct DocumentStickerJSONLRecord: Codable {
    public let namespace: Int32
    public let id: Int64
    public let captionPrimary: String
    public let captionEnglish: String
    public let tags: [String]
    public let hasText: Bool

    public init(namespace: Int32, id: Int64, captionPrimary: String, captionEnglish: String, tags: [String], hasText: Bool) {
        self.namespace = namespace
        self.id = id
        self.captionPrimary = captionPrimary
        self.captionEnglish = captionEnglish
        self.tags = tags
        self.hasText = hasText
    }

    public var isValid: Bool {
        !captionEnglish.isEmpty && captionPrimary.utf16.prefix(4097).count <= 4096 && captionEnglish.utf16.prefix(4097).count <= 4096 &&
        (3...192).contains(tags.count) && tags.allSatisfy { $0.utf16.prefix(8193).count <= 8192 }
    }
}

public struct DocumentStickerJSONLBatch: Codable {
    public let identity: DocumentStickerJSONLIdentity
    public let nextOffset: Int64
    public let records: [DocumentStickerJSONLRecord]
    public let rejected: Int
    public let complete: Bool

    public init(identity: DocumentStickerJSONLIdentity, nextOffset: Int64, records: [DocumentStickerJSONLRecord], rejected: Int, complete: Bool) {
        self.identity = identity
        self.nextOffset = nextOffset
        self.records = records
        self.rejected = rejected
        self.complete = complete
    }

    public var isValid: Bool {
        (0...Int64(DocumentStickerJSONLLimits.maximumFileBytes)).contains(identity.size) && (0...identity.size).contains(nextOffset) &&
        records.count <= DocumentStickerJSONLLimits.maximumBatch && records.allSatisfy(\.isValid) && rejected >= 0 && rejected <= DocumentStickerJSONLLimits.maximumScanBytes && complete == (nextOffset == identity.size)
    }
}
