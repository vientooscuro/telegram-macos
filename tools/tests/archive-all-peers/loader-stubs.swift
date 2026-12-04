import Foundation
final class DocumentCancellation {
    private let queue = DispatchQueue(label: "stub")
    private var cancelled = false
    func cancel() { queue.sync { cancelled = true } }
    var isCancelled: Bool { queue.sync { cancelled } }
}
struct DocumentArchivePeersScope {
    let profile: String
    let accountRecord: Int64
    let user: Int64
    let sourceIdentity: Data
}
struct DocumentArchivePeersCheckpoint {
    let scope: DocumentArchivePeersScope
    let cursor: String?
    let generation: UInt64
    let scanning: Bool
    let pending: [String]
    let retained: [String]
    let confirmed: [Int64]
}
final class DocumentClient {
    static let fast = DocumentClient()
    func parseArchivePeersCheckpoint(data: Data, completion: @escaping (DocumentArchivePeersCheckpoint?) -> Void) -> DocumentCancellation { DocumentCancellation() }
}
