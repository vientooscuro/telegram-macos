import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentChannelReactionBackupTests: XCTestCase {
    func testIOSChannelReactionSettingRoundTrip() throws {
        let field = try XCTUnwrap(DocumentSettingsBackupField(rawValue: "hideChannelPostReactions"))
        XCTAssertTrue(field.accepts(.flag(true)))
        XCTAssertFalse(field.accepts(.text("true")))
        let data = try DocumentSettingsBackup.exportData([field: .flag(true)], version: "1", build: "1")
        let encoded = try XCTUnwrap(DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.settingsBackup.rawValue, surface: nil))
        let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: encoded)
        XCTAssertEqual(parsed.settings["hideChannelPostReactions"], .flag(true))
    }
}
