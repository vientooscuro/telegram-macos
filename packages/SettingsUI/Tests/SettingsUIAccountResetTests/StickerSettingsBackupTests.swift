import DocumentXPC
import XCTest

final class StickerSettingsBackupTests: XCTestCase {
    func testStickerOptionsUseThePortableIOSKeysAndValidateTheirValues() {
        XCTAssertEqual(DocumentSettingsBackupField.hideStickerStatus.rawValue, "hideStickerStatus")
        XCTAssertEqual(DocumentSettingsBackupField.hideStickerChecks.rawValue, "hideStickerChecks")
        XCTAssertTrue(DocumentSettingsBackupField.hideStickerStatus.accepts(.flag(true)))
        XCTAssertTrue(DocumentSettingsBackupField.hideStickerChecks.accepts(.flag(false)))
        XCTAssertTrue(DocumentSettingsBackupField.stickerSizePercent.accepts(.integer(50)))
        XCTAssertTrue(DocumentSettingsBackupField.stickerSizePercent.accepts(.integer(150)))
        XCTAssertFalse(DocumentSettingsBackupField.stickerSizePercent.accepts(.integer(49)))
        XCTAssertFalse(DocumentSettingsBackupField.stickerSizePercent.accepts(.integer(151)))
        XCTAssertFalse(DocumentSettingsBackupField.stickerSizePercent.accepts(.flag(true)))
    }
}
