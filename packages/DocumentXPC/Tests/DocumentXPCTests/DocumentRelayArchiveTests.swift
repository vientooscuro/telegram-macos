import Foundation
import XCTest
@testable import DocumentXPC
@testable import DocumentServer

final class DocumentRelayArchiveTests: XCTestCase {
    func testRequestUsesAccountCredentialAndServerDeletionFilter() throws {
        let request = try XCTUnwrap(DocumentRelayArchiveRequest.make(
            origin: URL(string: "https://archive.example.invalid")!, token: "test-account-token",
            accountId: 42, peer: .channel(173), limit: 50, offset: 100
        ))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/v1/archive-messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-account-token")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Device-Token"))
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), [
            "peer": "-1000000000173", "tg_user_id": "42", "deleted_only": "1", "limit": "50", "offset": "100", "media_revisions": "1",
        ])
    }

    func testRequestRejectsUnsafeOriginAndHeaderInjection() {
        for origin in ["http://archive.example.invalid", "https://u:p@archive.example.invalid", "https://archive.example.invalid/?a=1"] {
            XCTAssertNil(DocumentRelayArchiveRequest.make(origin: URL(string: origin)!, token: "test", accountId: 42, peer: .group(1), limit: 50, offset: 0))
        }
        XCTAssertNil(DocumentRelayArchiveRequest.make(origin: URL(string: "https://archive.example.invalid")!, token: "x\r\ny", accountId: 42, peer: .user(1), limit: 50, offset: 0))
    }

    func testMediaRequestUsesTheAccountAndSignedPeer() throws {
        let origin = try XCTUnwrap(URL(string: "https://archive.example.invalid"))
        let request = try XCTUnwrap(DocumentRelayArchiveRequest.makeMedia(origin: origin, token: "fixture", accountId: 42, peer: .channel(173), messageId: 17))
        XCTAssertEqual(request.url?.path, "/v1/archive-media")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), [
            "peer": "-1000000000173", "tg_user_id": "42", "message_id": "17"
        ])
        XCTAssertNil(DocumentRelayArchiveRequest.makeMedia(origin: origin, token: "fixture", accountId: 42, peer: .group(173), messageId: 0))
    }

    func testOptionalMediaPreservesLegacyTextAndDropsMalformedDescriptors() throws {
        let data = Data(#"{"archive_scope":"account-v1","messages":[{"message_id":1,"text":"Old","date":"2026-01-01T00:00:00Z","outgoing":false},{"message_id":2,"text":"","date":"2026-01-01T00:00:00Z","outgoing":false,"media":{"kind":"voice","mime_type":"audio/ogg","size":123,"duration":2.25}},{"message_id":3,"text":"Caption","date":"2026-01-01T00:00:00Z","outgoing":true,"media":{"kind":"sticker","mime_type":"image/webp","size":999999999}}],"has_more":false,"next_offset":3}"#.utf8)
        let reply = try XCTUnwrap(DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.relayArchive.rawValue, surface: nil))
        let page = try XCTUnwrap(DocumentRelayArchiveWire.decode(reply))
        XCTAssertEqual(page.messages.map(\.text), ["Old", "", "Caption"])
        XCTAssertEqual(page.messages[1].media, .init(kind: .voice, mimeType: "audio/ogg", size: 123, duration: 2.25))
        XCTAssertNil(page.messages[0].media)
        XCTAssertNil(page.messages[2].media)
        XCTAssertTrue(page.acceptsCursor(offset: 0, limit: 50))
        XCTAssertNil(DocumentRelayArchiveWire.decode(reply.dropLast()))
    }

    func testLoaderRejectsRedirectsAndAdvertisedOversizedBodies() {
        let url = URL(string: "https://archive.example.invalid/v1/archive-messages")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let loader = DocumentRelayArchiveLoader { _ in XCTFail("No task was started") }
        loader.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: url)) { next in
            XCTAssertNil(next)
        }

        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": "application/json",
            "Content-Length": String(DocumentRelayArchiveWire.maximumInputBytes + 1),
        ])!
        let bodyLoader = DocumentRelayArchiveLoader { _ in XCTFail("No task was started") }
        bodyLoader.urlSession(session, dataTask: task, didReceive: response) { disposition in
            XCTAssertEqual(disposition, .cancel)
        }
    }

    func testSandboxRejectsLegacyAndUnknownArchiveScopes() {
        let missing = Data(#"{"messages":[],"has_more":false,"next_offset":0}"#.utf8)
        let unknown = Data(#"{"archive_scope":"legacy","messages":[],"has_more":false,"next_offset":0}"#.utf8)
        XCTAssertNil(DocumentRelayArchiveParser.parse(missing))
        XCTAssertNil(DocumentRelayArchiveParser.parse(unknown))
    }

    func testSandboxWirePreservesEmptyPageAndProgress() throws {
        let empty = Data(#"{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":200}"#.utf8)
        let reply = try XCTUnwrap(DocumentRelayArchiveParser.parse(empty))
        let page = try XCTUnwrap(DocumentRelayArchiveWire.decode(reply))
        XCTAssertTrue(page.messages.isEmpty)
        XCTAssertTrue(page.acceptsCursor(offset: 0, limit: 200))
        XCTAssertFalse(page.acceptsCursor(offset: 200, limit: 200))
        XCTAssertFalse(page.acceptsCursor(offset: 0, limit: 100))
    }

    func testSandboxPreservesPlainTextAnd64BitSenderAndRejectsMalformedData() throws {
        let good = Data(#"{"archive_scope":"account-v1","messages":[{"message_id":5,"text":"<tag>","sender_id":4294967297,"date":"2026-01-01T00:00:00.125+00:00","outgoing":false}],"has_more":false,"next_offset":1}"#.utf8)
        let reply = try XCTUnwrap(DocumentRelayArchiveParser.parse(good))
        let page = try XCTUnwrap(DocumentRelayArchiveWire.decode(reply))
        XCTAssertEqual(page.messages.first?.text, "<tag>")
        XCTAssertEqual(page.messages.first?.senderId, 4_294_967_297)
        XCTAssertEqual(page.messages.first?.date, 1_767_225_600)
        XCTAssertNil(DocumentRelayArchiveWire.decode(reply + Data([0])))
        let invalid = Data(#"{"archive_scope":"account-v1","messages":[{"message_id":2147483648,"date":"2026-01-01T00:00:00Z"}],"has_more":false,"next_offset":1}"#.utf8)
        XCTAssertNil(DocumentRelayArchiveParser.parse(invalid))
    }
}
