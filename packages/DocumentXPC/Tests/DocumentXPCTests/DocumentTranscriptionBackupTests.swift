import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentTranscriptionBackupTests: XCTestCase {
    func testIOSBackendValuesRoundTrip() throws {
        for name in ["default", "apple"] {
            let value = DocumentSettingsBackupValue.text(name)
            XCTAssertTrue(DocumentSettingsBackupField.transcriptionBackend.accepts(value))
            let data = try DocumentSettingsBackup.exportData([.transcriptionBackend: value], version: "1", build: "1")
            let encoded = try XCTUnwrap(DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.settingsBackup.rawValue, surface: nil))
            let result = try JSONDecoder().decode(DocumentSettingsBackup.self, from: encoded)
            XCTAssertEqual(result.settings["transcriptionBackend"], value)
        }
        XCTAssertFalse(DocumentSettingsBackupField.transcriptionBackend.accepts(.text("unknown")))
    }
}
