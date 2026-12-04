import Foundation
import DocumentXPC

enum DocumentRelayArchivePeerRetryParser {
    private struct Reply: Decodable {
        let value: DocumentRelayArchivePeerRetryResult

        private enum CodingKeys: String, CodingKey { case status, peerId }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let status = try fields.decode(String.self, forKey: .status)
            if status == "available" {
                value = .available(try fields.decode(Int64.self, forKey: .peerId))
            } else if status == "denied", !fields.contains(.peerId) {
                value = .denied
            } else {
                throw DecodingError.dataCorruptedError(forKey: .status, in: fields, debugDescription: "Invalid retry status")
            }
        }
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayArchivePeerRetryWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let reply = try? decoder.decode(Reply.self, from: data) else { return nil }
        return DocumentRelayArchivePeerRetryWire.encode(reply.value)
    }
}

enum DocumentRelayArchivePeerRetryErrorParser {
    private struct Reply: Decodable {
        let error: String
        let restartScan: Bool
        let retainRetry: Bool
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayArchivePeerRetryWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let reply = try? decoder.decode(Reply.self, from: data), reply.error == "invalid archive retry token",
              reply.restartScan, reply.retainRetry else { return nil }
        return DocumentRelayArchivePeerRetryWire.retainRestartReply()
    }
}
