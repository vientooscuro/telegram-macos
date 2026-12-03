import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentSettingsBackupTests: XCTestCase {
    func testExportsIOSCompatibleEnvelopeAndRoundTripsSupportedValues() throws {
        let input: [DocumentSettingsBackupField: DocumentSettingsBackupValue] = [
            .messageBookmarks: .flag(true),
            .defaultVideoQuality: .integer(1),
            .messageMenuOrder: .items(["reply", "copy"]),
            .translationBackend: .text("default")
        ]
        let exported = try DocumentSettingsBackup.exportData(input, version: "1.0", build: "42", date: Date(timeIntervalSince1970: 0))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        XCTAssertEqual(root["app"] as? String, "BananaGram")
        XCTAssertEqual(root["version"] as? String, "1.0")
        XCTAssertEqual(root["build"] as? String, "42")
        XCTAssertEqual(root["exportedAt"] as? String, "1970-01-01T00:00:00Z")
        let parsed = try XCTUnwrap(parse(exported))
        XCTAssertTrue(parsed.isValid)
        XCTAssertEqual(parsed.settings, Dictionary(uniqueKeysWithValues: input.map { ($0.key.rawValue, $0.value) }))
        XCTAssertTrue(parsed.unsupported.isEmpty)
        XCTAssertTrue(parsed.invalid.isEmpty)
    }

    func testSkipsExcludedAndInvalidFieldsAndReportsUnsupportedSettings() throws {
        let settings: [String: Any] = [
            "messageBookmarks": true,
            "pinBeyondLimit": 1,
            "defaultVideoQuality": true,
            "translationBackend": "unknown",
            "hideMentionNotifications": true,
            "hideAIButton": true,
            "defaultSendFormatting": 4,
            "bad name": true,
            "deeplApiKey": "example",
            "regexMessageFilterPatterns": ["example"],
            "duressPasscodeAction": 1
        ]
        let data = try JSONSerialization.data(withJSONObject: ["app": "BananaGram", "settings": settings])
        let parsed = try XCTUnwrap(parse(data))
        XCTAssertTrue(parsed.isValid)
        XCTAssertEqual(parsed.settings, ["messageBookmarks": .flag(true), "hideAIButton": .flag(true), "defaultSendFormatting": .integer(4)])
        XCTAssertEqual(parsed.invalid, ["defaultVideoQuality", "pinBeyondLimit", "translationBackend"])
        XCTAssertEqual(parsed.unsupported, ["hideMentionNotifications"])
        XCTAssertEqual(parsed.unlistedCount, 1)
    }

    func testRejectsUnrecognizedEnvelope() throws {
        let data = try JSONSerialization.data(withJSONObject: ["app": "Other", "settings": [:]])
        XCTAssertNil(parse(data))
    }

    private func parse(_ data: Data) -> DocumentSettingsBackup? {
        guard let result = DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.settingsBackup.rawValue, surface: nil) else { return nil }
        return try? JSONDecoder().decode(DocumentSettingsBackup.self, from: result)
    }
}
