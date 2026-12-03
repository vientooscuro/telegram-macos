import Foundation
import XCTest
@testable import DocumentServer
@testable import DocumentXPC

final class DocumentRelayProvisioningTests: XCTestCase {
    func testChallengeAndGrantRoundTripThroughTheSandboxParser() throws {
        let challenge = Data(#"{"login_id":"0123456789abcdef0123456789abcdef","token":"AQID"}"#.utf8)
        let grant = Data(#"{"tg_user_id":4294967296,"account_token":"fixture"}"#.utf8)
        let kind = DocumentNativeKind.relayProvisioning.rawValue
        guard case let .challenge(id, token)? = DocumentWire.decode(
            DocumentRelayProvisioningReply.self, data: DocumentNativeParser.parse(data: challenge, kind: kind, surface: nil)
        ) else { return XCTFail("Expected a login challenge") }
        XCTAssertEqual(id, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(token, Data([1, 2, 3]))
        guard case let .grant(userID, bearer)? = DocumentWire.decode(
            DocumentRelayProvisioningReply.self, data: DocumentNativeParser.parse(data: grant, kind: kind, surface: nil)
        ) else { return XCTFail("Expected an account grant") }
        XCTAssertEqual(userID, 4294967296)
        XCTAssertEqual(bearer, "fixture")
    }

    func testParserRejectsMalformedAndOversizedReplies() {
        for text in [
            #"{"login_id":"0123456789abcdef0123456789abcdef","token":"%%%"}"#,
            #"{"tg_user_id":42,"account_token":"fixture\r\n"}"#,
            #"{"tg_user_id":0,"account_token":"fixture"}"#,
            #"{"login_id":"0123456789abcdef0123456789abcdef","token":"AQID","tg_user_id":42,"account_token":"fixture"}"#,
            #"{"tg_user_id":42,"account_token":"fixture"}"# + String(repeating: " ", count: 4096),
        ] {
            XCTAssertNil(DocumentRelayProvisioningParser.parse(Data(text.utf8)))
        }
    }

    func testPairingStartsWithoutAnOperatorCredential() throws {
        let request = try XCTUnwrap(DocumentRelayProvisioningClient.makeRequest(step: .begin(userID: 4294967296)))
        XCTAssertEqual(request.url?.path, "/v1/pairing/begin")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(body, ["tg_user_id": "4294967296"])
    }

    func testPasswordRequestKeepsCredentialsOutOfTheURL() throws {
        let request = try XCTUnwrap(DocumentRelayProvisioningClient.makeRequest(
            step: .password(id: "pending", password: "fixture-password")
        ))
        XCTAssertEqual(request.url?.host, "push.gelfand.dev")
        XCTAssertEqual(request.url?.path, "/v1/pairing/password")
        XCTAssertTrue(request.url?.query?.isEmpty ?? true)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer pending")
        let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(body, ["password": "fixture-password"])
    }
}
