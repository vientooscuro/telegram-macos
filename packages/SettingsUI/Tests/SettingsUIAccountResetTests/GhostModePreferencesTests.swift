import InAppSettings
import TelegramCore
import XCTest

final class GhostModePreferencesTests: XCTestCase {
    func testEveryEngineSettingChangesIndependently() {
        let original = ForkGhostModeSettings.State()
        for option in GhostModeOption.allCases where option != .askBeforeStory {
            let updated = option.changing(true, in: original)
            XCTAssertTrue(option.isEnabled(in: updated))
            for other in GhostModeOption.allCases where other != option {
                XCTAssertFalse(other.isEnabled(in: updated))
            }
            XCTAssertEqual(option.changing(false, in: updated), original)
        }
    }

    func testStoryPromptDoesNotChangeEnginePrivacy() {
        let original = ForkGhostModeSettings.State(suppressStoryViews: true)
        XCTAssertEqual(GhostModeOption.askBeforeStory.changing(true, in: original), original)
    }
}
