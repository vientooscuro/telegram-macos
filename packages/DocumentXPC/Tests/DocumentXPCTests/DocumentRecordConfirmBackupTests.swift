import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentRecordConfirmBackupTests: XCTestCase {
    func testIOSConfirmVoiceSendFieldRoundTrips() throws {
        let data = try JSONSerialization.data(withJSONObject: ["app": "BananaGram", "settings": ["confirmVoiceSend": true]])
        let encoded = try XCTUnwrap(DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.settingsBackup.rawValue, surface: nil))
        let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: encoded)
        XCTAssertEqual(parsed.settings["confirmVoiceSend"], .flag(true))
        XCTAssertFalse(parsed.unsupported.contains("confirmVoiceSend"))
        let field = try XCTUnwrap(DocumentSettingsBackupField(rawValue: "confirmVoiceSend"))
        let exported = try DocumentSettingsBackup.exportData([field: .flag(true)], version: "1", build: "1")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        let settings = try XCTUnwrap(object["settings"] as? [String: Bool])
        XCTAssertEqual(settings["confirmVoiceSend"], true)
    }
}
