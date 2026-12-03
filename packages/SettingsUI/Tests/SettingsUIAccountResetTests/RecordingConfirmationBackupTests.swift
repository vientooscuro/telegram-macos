import DocumentXPC
import InAppSettings
import XCTest
@testable import SettingsUI

final class RecordingConfirmationBackupTests: XCTestCase {
    func testIOSBackupImportsAndExportsRecordingConfirmation() throws {
        let previous = FastSettings.previewRecordingBeforeSend
        defer { FastSettings.previewRecordingBeforeSend = previous }
        FastSettings.previewRecordingBeforeSend = false

        let field = try XCTUnwrap(DocumentSettingsBackupField(rawValue: "confirmVoiceSend"))
        XCTAssertEqual(SettingsBackupAdapter.snapshot()[field], .flag(false))
        let backup = DocumentSettingsBackup(settings: ["confirmVoiceSend": .flag(true)], unsupported: [], invalid: [], unlistedCount: 0)
        XCTAssertTrue(SettingsBackupAdapter.apply(SettingsBackupAdapter.preview(backup)))
        XCTAssertTrue(FastSettings.previewRecordingBeforeSend)
        XCTAssertEqual(SettingsBackupAdapter.snapshot()[field], .flag(true))
    }
}
