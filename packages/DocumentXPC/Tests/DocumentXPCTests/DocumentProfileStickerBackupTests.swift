import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentProfileStickerBackupTests: XCTestCase {
    func testIOSSettingsRoundTrip() throws {
        let values: [DocumentSettingsBackupField: DocumentSettingsBackupValue] = [
            .disableProfileMusicAutoplay: .flag(true),
            .onlyAddedStickers: .flag(true),
        ]
        let data = try DocumentSettingsBackup.exportData(values, version: "1", build: "1")
        let encoded = try XCTUnwrap(DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.settingsBackup.rawValue, surface: nil))
        let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: encoded)
        XCTAssertEqual(parsed.settings["disableProfileMusicAutoplay"], .flag(true))
        XCTAssertEqual(parsed.settings["onlyAddedStickers"], .flag(true))
    }
}
