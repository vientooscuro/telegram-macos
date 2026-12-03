import InAppSettings
import Foundation
import XCTest

final class ArchiveLockCredentialTests: XCTestCase {
    func testChangingPasswordKeepsHiddenAccountOwnerAndInvalidatesOldPassword() throws {
        let original = try XCTUnwrap(ArchiveLockCredential.make(password: "fixture password"))
        let rotated = try XCTUnwrap(ArchiveLockCredential.make(password: "new fixture password", authorizationID: original.authorizationID))

        XCTAssertTrue(original.verifies(password: "fixture password"))
        XCTAssertEqual(rotated.authorizationID, original.authorizationID)
        XCTAssertFalse(rotated.verifies(password: "fixture password"))
        XCTAssertTrue(rotated.verifies(password: "new fixture password"))
    }

    func testPasswordIsCaseSensitiveAndRejectsShortOrOversizedInputs() throws {
        XCTAssertNil(ArchiveLockCredential.make(password: "123"))
        XCTAssertNil(ArchiveLockCredential.make(password: String(repeating: "a", count: 257)))
        let credential = try XCTUnwrap(ArchiveLockCredential.make(password: "Fixture"))
        XCTAssertFalse(credential.verifies(password: "fixture"))
        XCTAssertFalse(credential.verifies(password: "Fixture "))
    }

    func testBiometricOptInPreservesVerifierAndIsPerCredential() throws {
        let password = "fixture password"
        let passwordOnly = try XCTUnwrap(ArchiveLockCredential.make(password: password))
        XCTAssertFalse(passwordOnly.usesBiometrics)
        let updated = passwordOnly.withBiometrics(true)
        let restored = try JSONDecoder().decode(ArchiveLockCredential.self, from: JSONEncoder().encode(updated))
        XCTAssertTrue(restored.usesBiometrics)
        XCTAssertEqual(restored.authorizationID, passwordOnly.authorizationID)
        XCTAssertTrue(restored.verifies(password: password))
        XCTAssertEqual(restored.withBiometrics(false), passwordOnly)
    }
}
