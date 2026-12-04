import Foundation
import XCTest
@testable import DocumentXPC
@testable import DocumentServer

final class DocumentRelayArchivePeersTests: XCTestCase {
    private let origin = URL(string: "https://archive.example.invalid")!

    func testRequestScopesOpaqueCursorToAccountAndBounds() throws {
        let cursor = DocumentRelayArchivePeersCursor(token: "opaque_abc-123", accountId: 42)
        let request = try XCTUnwrap(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 42, limit: 100, cursor: cursor))
        XCTAssertEqual(request.url?.path, "/v1/archive-peers")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), ["tg_user_id": "42", "limit": "100", "cursor": "opaque_abc-123"])
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 43, limit: 100, cursor: cursor))
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 42, limit: 101, cursor: nil))
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: origin, token: "bad\r\nheader", accountId: 42, limit: 1, cursor: nil))
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: URL(string: "http://archive.example.invalid")!, token: "fixture", accountId: 42, limit: 1, cursor: nil))
    }

    func testSandboxParsesEmptyFilteredPageAndBoundsItsReply() throws {
        let json = Data(#"{"archive_scope":"account-v1","peer_ids":[],"has_more":true,"next_cursor":"opaque_abc-123","pagination_version":1}"#.utf8)
        let reply = try XCTUnwrap(DocumentNativeParser.parse(data: json, kind: DocumentNativeKind.relayArchivePeers.rawValue, surface: nil))
        let page = try XCTUnwrap(DocumentRelayArchivePeersWire.decode(reply))
        XCTAssertEqual(page.peerIds, [])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.nextCursor, "opaque_abc-123")
        XCTAssertTrue(page.matches(limit: 10, previous: nil))
        XCTAssertFalse(page.matches(limit: 10, previous: "opaque_abc-123"))
        XCTAssertNil(DocumentRelayArchivePeersWire.decode(reply + Data([0])))
        XCTAssertNil(DocumentRelayArchivePeersWire.decode(reply.dropLast()))
    }

    func testSandboxPreservesSignedPeerIdsAndEnforcesRequestedLimit() throws {
        let json = Data(#"{"archive_scope":"account-v1","peer_ids":[-9223372036854775807,-1000000000173,-1,1,9223372036854775807],"has_more":false,"next_cursor":null,"pagination_version":1}"#.utf8)
        let reply = try XCTUnwrap(DocumentRelayArchivePeersParser.parse(json))
        let page = try XCTUnwrap(DocumentRelayArchivePeersWire.decode(reply))
        XCTAssertEqual(page.peerIds, [Int64.min + 1, -1_000_000_000_173, -1, 1, Int64.max])
        XCTAssertTrue(page.matches(limit: 5, previous: nil))
        XCTAssertFalse(page.matches(limit: 4, previous: nil))
        XCTAssertFalse(page.hasMore)
        XCTAssertNil(page.cursor(accountId: 42))
    }

    func testSandboxRejectsInvalidOrInconsistentPages() {
        let invalid = [
            #"{"archive_scope":"legacy","peer_ids":[],"has_more":false,"next_cursor":null,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[0],"has_more":false,"next_cursor":null,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[-9223372036854775808],"has_more":false,"next_cursor":null,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[-1,-1],"has_more":false,"next_cursor":null,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[2,1],"has_more":false,"next_cursor":null,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":true,"next_cursor":null,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":false,"next_cursor":"x","pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":false,"pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":true,"next_cursor":"invalid=","pagination_version":1}"#,
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":false,"next_cursor":null,"pagination_version":2}"#,
        ]
        for source in invalid {
            XCTAssertNil(DocumentRelayArchivePeersParser.parse(Data(source.utf8)), source)
        }
        let many = (1...101).map(String.init).joined(separator: ",")
        let tooMany = "{\"archive_scope\":\"account-v1\",\"peer_ids\":[\(many)],\"has_more\":false,\"next_cursor\":null,\"pagination_version\":1}"
        XCTAssertNil(DocumentRelayArchivePeersParser.parse(Data(tooMany.utf8)))
        XCTAssertNil(DocumentRelayArchivePeersParser.parse(Data(repeating: 32, count: DocumentRelayArchivePeersWire.maximumInputBytes + 1)))
    }
}
