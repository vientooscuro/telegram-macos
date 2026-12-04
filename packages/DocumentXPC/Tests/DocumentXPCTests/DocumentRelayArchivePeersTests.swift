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

    func testSandboxRecognizesOnlyExplicitCursorRestart() throws {
        let valid = Data(#"{"error":"invalid archive cursor","restart_scan":true}"#.utf8)
        let parsed = try XCTUnwrap(DocumentNativeParser.parse(data: valid, kind: DocumentNativeKind.relayArchivePeersError.rawValue, surface: nil))
        XCTAssertTrue(DocumentRelayArchivePeersErrorWire.isRestart(parsed))
        for source in [#"{"error":"bad request","restart_scan":true}"#,
                       #"{"error":"invalid archive cursor","restart_scan":false}"#,
                       #"{"error":"invalid archive cursor"}"#, "not json"] {
            XCTAssertNil(DocumentRelayArchivePeersErrorParser.parse(Data(source.utf8)))
        }
        XCTAssertNil(DocumentRelayArchivePeersErrorParser.parse(Data(repeating: 32, count: DocumentRelayArchivePeersErrorWire.maximumInputBytes + 1)))
    }

    func testOnlyPeersLoaderCapturesBoundedBadRequestJSON() {
        let url = URL(string: "https://archive.example.invalid/v1/archive-peers")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let response = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        var captured: Data?
        let loader = DocumentRelayArchiveLoader(badRequest: { captured = $0 }, completion: { _ in XCTFail("Unexpected completion") })
        loader.urlSession(session, dataTask: task, didReceive: response) { XCTAssertEqual($0, .allow) }
        let body = Data(#"{"error":"invalid archive cursor","restart_scan":true}"#.utf8)
        loader.urlSession(session, dataTask: task, didReceive: body)
        loader.urlSession(session, task: task, didCompleteWithError: nil)
        XCTAssertEqual(captured, body)

        var ordinary: DocumentRelayArchiveFailure?
        let defaultLoader = DocumentRelayArchiveLoader { if case let .failure(error) = $0 { ordinary = error } }
        defaultLoader.urlSession(session, dataTask: task, didReceive: response) { XCTAssertEqual($0, .cancel) }
        defaultLoader.urlSession(session, task: task, didCompleteWithError: nil)
        XCTAssertEqual(ordinary, .serverStatus(400))

        var oversized: DocumentRelayArchiveFailure?
        let oversizedLoader = DocumentRelayArchiveLoader(badRequest: { _ in XCTFail("Unexpected error body") }, completion: { if case let .failure(error) = $0 { oversized = error } })
        let large = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: ["Content-Type": "application/json", "Content-Length": "1025"])!
        oversizedLoader.urlSession(session, dataTask: task, didReceive: large) { XCTAssertEqual($0, .cancel) }
        oversizedLoader.urlSession(session, task: task, didCompleteWithError: nil)
        XCTAssertEqual(oversized, .responseTooLarge)

        var nonJSON: DocumentRelayArchiveFailure?
        let nonJSONLoader = DocumentRelayArchiveLoader(badRequest: { _ in XCTFail("Unexpected error body") }, completion: { if case let .failure(error) = $0 { nonJSON = error } })
        let text = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: ["Content-Type": "text/plain"])!
        nonJSONLoader.urlSession(session, dataTask: task, didReceive: text) { XCTAssertEqual($0, .cancel) }
        nonJSONLoader.urlSession(session, task: task, didCompleteWithError: nil)
        XCTAssertEqual(nonJSON, .serverStatus(400))
    }

    func testBadRequestClassificationAndCancellation() {
        let data = Data("fixture".utf8)
        let cancellation = DocumentCancellation()
        var parsed: ((Bool) -> Void)?
        let operation = DocumentCancellation()
        var result: DocumentRelayArchiveFailure?
        ArchivePeersRelayClient.handleBadRequest(data, hasCursor: true, cancellation: cancellation, parse: { _, completion in
            parsed = completion
            return operation
        }, completion: { result = $0 })
        parsed?(true)
        XCTAssertEqual(result, .restartScan)

        result = nil
        ArchivePeersRelayClient.handleBadRequest(data, hasCursor: true, cancellation: DocumentCancellation(), parse: { _, completion in
            completion(false)
            return DocumentCancellation()
        }, completion: { result = $0 })
        XCTAssertEqual(result, .serverStatus(400))

        result = nil
        let cancelled = DocumentCancellation()
        let delayed = DocumentCancellation()
        ArchivePeersRelayClient.handleBadRequest(data, hasCursor: true, cancellation: cancelled, parse: { _, completion in
            parsed = completion
            return delayed
        }, completion: { result = $0 })
        cancelled.cancel()
        parsed?(true)
        XCTAssertTrue(delayed.isCancelled)
        XCTAssertNil(result)

        ArchivePeersRelayClient.handleBadRequest(data, hasCursor: false, cancellation: DocumentCancellation(), parse: { _, _ in
            XCTFail("An initial request has no cursor to reset")
            return DocumentCancellation()
        }, completion: { result = $0 })
        XCTAssertEqual(result, .serverStatus(400))
    }

    func testV2RequestBoundsKnownTokensAndPreservesV1() throws {
        let known = (0..<100).map { DocumentRelayArchivePeerRetryToken(token: String(format: "%034d", $0), accountId: 42) }
        let options = DocumentRelayArchivePeersDeferredOptions(capacity: 0, knownRetry: known)
        let request = try XCTUnwrap(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 42, limit: 100, cursor: nil, deferred: options))
        XCTAssertLessThanOrEqual(try XCTUnwrap(request.url).absoluteString.utf8.count, 8192)
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.filter { $0.name == "known_retry" }.count, 100)
        XCTAssertEqual(query.first { $0.name == "defer" }?.value, "1")
        XCTAssertEqual(query.first { $0.name == "retry_capacity" }?.value, "0")
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 42, limit: 100, cursor: nil, deferred: .init(capacity: 1, knownRetry: known)))
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 43, limit: 1, cursor: nil, deferred: .init(capacity: 1, knownRetry: [known[0]])))
        XCTAssertNil(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 42, limit: 1, cursor: nil, deferred: .init(capacity: 0, knownRetry: [known[0], known[0]])))
        let legacy = try XCTUnwrap(DocumentRelayArchivePeersRequest.make(origin: origin, token: "fixture", accountId: 42, limit: 1, cursor: nil))
        XCTAssertFalse(try XCTUnwrap(legacy.url).absoluteString.contains("defer="))
    }

    func testV2PageBoundsDeferredAndAllowsRetryAfterEnd() throws {
        let token = String(repeating: "a", count: 34)
        let source = "{\"archive_scope\":\"account-v1\",\"peer_ids\":[-10,1],\"has_more\":false,\"next_cursor\":null,\"pagination_version\":2,\"deferred_peer_tokens\":[\"\(token)\"]}"
        let reply = try XCTUnwrap(DocumentNativeParser.parse(data: Data(source.utf8), kind: DocumentNativeKind.relayArchivePeers.rawValue, surface: nil))
        let page = try XCTUnwrap(DocumentRelayArchivePeersWire.decode(reply))
        XCTAssertEqual(page.paginationVersion, 2)
        XCTAssertEqual(page.peerIds, [-10, 1])
        XCTAssertEqual(page.deferredPeerTokens, [token])
        XCTAssertFalse(page.hasMore)
        XCTAssertTrue(page.matches(limit: 3, previous: nil, deferred: .init(capacity: 1, knownRetry: [])))
        XCTAssertFalse(page.matches(limit: 2, previous: nil, deferred: .init(capacity: 1, knownRetry: [])))
        XCTAssertFalse(page.matches(limit: 3, previous: nil, deferred: .init(capacity: 0, knownRetry: [])))
        XCTAssertFalse(page.matches(limit: 3, previous: nil, deferred: .init(capacity: 1, knownRetry: [.init(token: token, accountId: 42)])))
        XCTAssertFalse(page.matches(limit: 3, previous: nil, deferred: nil))
        XCTAssertEqual(page.retryTokens(accountId: 42), [.init(token: token, accountId: 42)])
        XCTAssertNil(DocumentRelayArchivePeersWire.decode(reply.dropLast()))
    }

    func testV2RejectsMalformedAndDuplicateTokens() {
        let token = String(repeating: "a", count: 34)
        for source in [
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":false,"next_cursor":null,"pagination_version":2}"#,
            "{\"archive_scope\":\"account-v1\",\"peer_ids\":[],\"has_more\":false,\"next_cursor\":null,\"pagination_version\":2,\"deferred_peer_tokens\":[\"\(token)\",\"\(token)\"]}",
            #"{"archive_scope":"account-v1","peer_ids":[],"has_more":false,"next_cursor":null,"pagination_version":2,"deferred_peer_tokens":["short"]}"#,
            "{\"archive_scope\":\"account-v1\",\"peer_ids\":[],\"has_more\":false,\"next_cursor\":null,\"pagination_version\":1,\"deferred_peer_tokens\":[\"\(token)\"]}",
        ] {
            XCTAssertNil(DocumentRelayArchivePeersParser.parse(Data(source.utf8)))
        }
    }

    func testRetryRequestAndResponseAreBoundedAndAccountScoped() throws {
        let retry = DocumentRelayArchivePeerRetryToken(token: String(repeating: "a", count: 34), accountId: 42)
        let request = try XCTUnwrap(DocumentRelayArchivePeerRetryRequest.make(origin: origin, token: "fixture", accountId: 42, retry: retry))
        XCTAssertEqual(request.url?.path, "/v1/archive-peer-retry")
        XCTAssertNil(DocumentRelayArchivePeerRetryRequest.make(origin: origin, token: "fixture", accountId: 43, retry: retry))
        for (json, expected) in [(#"{"status":"available","peer_id":-55}"#, DocumentRelayArchivePeerRetryResult.available(-55)),
                                 (#"{"status":"denied"}"#, .denied)] {
            let data = try XCTUnwrap(DocumentNativeParser.parse(data: Data(json.utf8), kind: DocumentNativeKind.relayArchivePeerRetry.rawValue, surface: nil))
            XCTAssertEqual(DocumentRelayArchivePeerRetryWire.decode(data), expected)
            XCTAssertNil(DocumentRelayArchivePeerRetryWire.decode(data + Data([0])))
        }
        for invalid in [#"{"status":"denied","peer_id":-55}"#, #"{"status":"available","peer_id":0}"#,
                        #"{"status":"available","peer_id":-9223372036854775808}"#, #"{"status":"unknown"}"#] {
            XCTAssertNil(DocumentRelayArchivePeerRetryParser.parse(Data(invalid.utf8)))
        }
    }

    func testRetryResetPreservesPendingAndCancellation() throws {
        let body = Data(#"{"error":"invalid archive retry token","restart_scan":true,"retain_retry":true}"#.utf8)
        let parsed = try XCTUnwrap(DocumentNativeParser.parse(data: body, kind: DocumentNativeKind.relayArchivePeerRetryError.rawValue, surface: nil))
        XCTAssertTrue(DocumentRelayArchivePeerRetryWire.isRetainRestart(parsed))
        for source in [#"{"error":"invalid archive retry token","restart_scan":true}"#,
                       #"{"error":"invalid archive retry token","restart_scan":true,"retain_retry":false}"#,
                       #"{"error":"bad request","restart_scan":true,"retain_retry":true}"#] {
            XCTAssertNil(DocumentRelayArchivePeerRetryErrorParser.parse(Data(source.utf8)))
        }
        var completion: ((Bool) -> Void)?
        let cancellation = DocumentCancellation()
        let operation = DocumentCancellation()
        var result: DocumentRelayArchiveFailure?
        ArchivePeerRetryRelayClient.handleBadRequest(body, cancellation: cancellation, parse: { _, callback in
            completion = callback
            return operation
        }, completion: { result = $0 })
        cancellation.cancel()
        completion?(true)
        XCTAssertTrue(operation.isCancelled)
        XCTAssertNil(result)
    }

    func testV2PageResetPreservesPendingAndRejectsUnrelatedErrors() {
        let cursorError = Data(#"{"error":"invalid archive cursor","restart_scan":true}"#.utf8)
        let retryError = Data(#"{"error":"invalid archive retry token","restart_scan":true,"retain_retry":true}"#.utf8)
        let unrelatedError = Data(#"{"error":"bad request","restart_scan":true,"retain_retry":true}"#.utf8)
        func classify(_ data: Data, cursor: Bool, pending: Bool) -> DocumentRelayArchiveFailure? {
            var result: DocumentRelayArchiveFailure?
            ArchivePeersRelayClient.handleV2BadRequest(data, hasCursor: cursor, hasKnownRetry: pending, cancellation: DocumentCancellation(), parse: { data, callback in
                let parsed = DocumentRelayArchivePeersErrorParser.parse(data)
                if let parsed, DocumentRelayArchivePeersErrorWire.isRestart(parsed) { callback(.restartScan) }
                else if let parsed, DocumentRelayArchivePeerRetryWire.isRetainRestart(parsed) { callback(.restartScanRetainingRetry) }
                else { callback(nil) }
                return DocumentCancellation()
            }, completion: { result = $0 })
            return result
        }
        XCTAssertEqual(classify(cursorError, cursor: true, pending: false), .restartScan)
        XCTAssertEqual(classify(cursorError, cursor: true, pending: true), .restartScanRetainingRetry)
        XCTAssertEqual(classify(retryError, cursor: false, pending: true), .restartScanRetainingRetry)
        XCTAssertEqual(classify(unrelatedError, cursor: true, pending: true), .serverStatus(400))
        XCTAssertEqual(classify(retryError, cursor: true, pending: false), .serverStatus(400))
    }
}
