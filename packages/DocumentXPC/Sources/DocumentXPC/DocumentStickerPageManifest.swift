import Foundation

public enum DocumentStickerPageLimits {
    public static let maximumBytes = 12 * 1024 * 1024
    public static let maximumRecords = 65_536
}

public struct DocumentStickerPageManifest: Codable {
    public struct Page: Codable {
        public let length: Int
        public let digest: Data

        public init(length: Int, digest: Data) {
            self.length = length
            self.digest = digest
        }
    }

    public let pages: [Page]

    public init(pages: [Page]) { self.pages = pages }

    public var isValid: Bool {
        guard pages.count <= 12000 else { return false }
        var total = 0
        for page in pages {
            guard (5...DocumentStickerPageLimits.maximumBytes).contains(page.length), page.digest.count == 32,
                  page.length <= 256 * 1024 * 1024 - total else { return false }
            total += page.length
        }
        return true
    }
}

public enum DocumentStickerPageManifestWire {
    public static func encode(_ manifest: DocumentStickerPageManifest) -> Data? {
        guard manifest.isValid else { return nil }
        var result = Data("TSPAGE2\0".utf8)
        var count = UInt32(manifest.pages.count).littleEndian
        withUnsafeBytes(of: &count) { result.append(contentsOf: $0) }
        for page in manifest.pages {
            var length = UInt32(page.length).littleEndian
            withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
            result.append(page.digest)
        }
        return result
    }
}

public extension DocumentClient {
    @discardableResult
    func parseStickerPageManifest(_ data: Data, completion: @escaping (DocumentStickerPageManifest?) -> Void) -> DocumentCancellation? {
        parseNativeValue(data: data, kind: .stickerPageManifest, decode: { data in
            guard let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: data), manifest.isValid else { return nil }
            return manifest
        }, completion: completion)
    }
}
