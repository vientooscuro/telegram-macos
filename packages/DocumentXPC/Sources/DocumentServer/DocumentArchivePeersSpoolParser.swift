import DocumentXPC
import Foundation

enum DocumentArchivePeersSpoolParser {
    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentArchivePeersSpoolWire.maximumInputBytes,
              let names = try? JSONDecoder().decode([String].self, from: data), names.count <= 100 else { return nil }
        var peers: [Int64] = []
        for name in names {
            let bytes = name.utf8
            guard bytes.count == 16, bytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let bits = UInt64(name, radix: 16) else { return nil }
            peers.append(Int64(bitPattern: bits))
        }
        return DocumentArchivePeersSpoolWire.encode(peers)
    }
}
