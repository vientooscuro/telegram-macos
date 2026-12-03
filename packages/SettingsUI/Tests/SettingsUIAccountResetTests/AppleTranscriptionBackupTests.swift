import DocumentXPC
import InAppSettings
import XCTest
@testable import SettingsUI

final class AppleTranscriptionBackupTests: XCTestCase {
    func testIOSBackendImportsAndExports() {
        let previous = ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled
        defer { ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled = previous }
        ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled = false
        XCTAssertEqual(SettingsBackupAdapter.snapshot()[.transcriptionBackend], .text("default"))
        let backup = DocumentSettingsBackup(settings: ["transcriptionBackend": .text("apple")], unsupported: [], invalid: [], unlistedCount: 0)
        XCTAssertTrue(SettingsBackupAdapter.apply(SettingsBackupAdapter.preview(backup)))
        XCTAssertTrue(ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled)
        XCTAssertEqual(SettingsBackupAdapter.snapshot()[.transcriptionBackend], .text("apple"))
    }
}
