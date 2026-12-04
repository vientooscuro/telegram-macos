import DocumentXPC
import Foundation

enum DocumentArchivePeersCheckpointParser {
    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentArchivePeersCheckpointWire.maximumInputBytes,
              let value = try? JSONDecoder().decode(DocumentArchivePeersCheckpoint.self, from: data) else { return nil }
        return DocumentArchivePeersCheckpointWire.encode(value)
    }
}
