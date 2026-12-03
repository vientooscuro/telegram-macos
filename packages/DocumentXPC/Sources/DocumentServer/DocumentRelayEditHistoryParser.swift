import Foundation
import DocumentXPC

enum DocumentRelayEditHistoryParser {
    private struct Page: Decodable {
        struct Version: Decodable {
            let version: Int64
            let text: String
            let editDate: String?
        }

        let editHistoryScope: String
        let accountId: Int64
        let peer: Int64
        let messageId: Int32
        let versions: [Version]
        let hasMore: Bool
        let nextVersion: Int64
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRelayEditHistoryWire.maximumInputBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let page = try? decoder.decode(Page.self, from: data), page.editHistoryScope == "account-v1",
              page.versions.count <= DocumentRelayEditHistoryWire.maximumVersions else { return nil }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var versions: [DocumentRelayEditVersion] = []
        for version in page.versions {
            let date: Date?
            if let text = version.editDate {
                guard text.utf8.count <= 40, let parsed = fractional.date(from: text) ?? iso.date(from: text) else { return nil }
                date = parsed
            } else {
                date = nil
            }
            versions.append(.init(version: version.version, text: version.text, editDate: date))
        }
        return DocumentRelayEditHistoryWire.encode(.init(accountId: page.accountId, peerId: page.peer, messageId: page.messageId,
                                                          versions: versions, hasMore: page.hasMore, nextVersion: page.nextVersion))
    }
}
