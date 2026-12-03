import Foundation
import XCTest
@testable import DocumentServer
@testable import DocumentXPC

final class DocumentForkReleaseTests: XCTestCase {
    private func release(_ tag: String, url: String? = nil, prerelease: Bool = false, draft: Bool = false) -> [String: Any] {
        ["tag_name": tag, "name": "Test", "html_url": url ?? "https://github.com/vientooscuro/telegram-macos/releases/tag/\(tag)", "body": "Notes", "draft": draft, "prerelease": prerelease]
    }
    private func parse(_ releases: [[String: Any]]) throws -> DocumentForkReleases? {
        let input = try JSONSerialization.data(withJSONObject: releases)
        return DocumentForkReleaseParser.parse(input).flatMap(DocumentForkReleaseWire.decode)
    }
    func testReleaseParsingAndDrafts() throws {
        let value = try XCTUnwrap(parse([release("build-278482", prerelease: true), release("build-278483", draft: true)]))
        XCTAssertEqual(value.releases, [.init(tag: "build-278482", title: "Test", notes: "Notes", build: 278482, prerelease: true)])
        XCTAssertTrue(value.hadEligibleReleases)
        XCTAssertEqual(try parse([])?.hadEligibleReleases, false)
    }
    func testRejectsUntrustedURLsTagsAndMalformedResponses() throws {
        XCTAssertEqual(try parse([release("build-1", url: "https://example.com/releases/tag/build-1")])?.releases, [])
        XCTAssertEqual(try parse([release("../../bad-1")])?.releases, [])
        XCTAssertEqual(try parse([release("v13.4.0")])?.releases, [])
        XCTAssertNil(DocumentForkReleaseParser.parse(Data("not-json".utf8)))
        XCTAssertNil(DocumentForkReleaseParser.parse(Data(repeating: 32, count: DocumentForkReleaseWire.maximumInputBytes + 1)))
    }
    func testClientUsesFakeTransportAndFiltersPrereleases() {
        let completed = expectation(description: "check")
        let release = DocumentForkRelease(tag: "build-278482", title: "Test", notes: "", build: 278482, prerelease: true)
        let client = DocumentForkReleaseClient(load: { request, _, reply in
            XCTAssertEqual(request.url?.host, "api.github.com")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            reply(.success(Data([1])))
        }, parse: { _, reply in
            reply(DocumentForkReleases(releases: [release], hadEligibleReleases: true))
            return DocumentCancellation()
        })
        client.check(currentBuild: 278481, includePrereleases: false, token: nil) { result in
            XCTAssertEqual(result, .noReleases)
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
    }

    func testClientRejectsInvalidTokenBeforeTransport() {
        let completed = expectation(description: "check")
        let client = DocumentForkReleaseClient(load: { _, _, _ in
            XCTFail("Invalid token must not be sent")
        }, parse: { _, _ in
            XCTFail("Invalid token must not be parsed")
            return DocumentCancellation()
        })
        client.check(currentBuild: 1, includePrereleases: true, token: "fake invalid") { result in
            XCTAssertEqual(result, .inaccessible)
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
    }
}
