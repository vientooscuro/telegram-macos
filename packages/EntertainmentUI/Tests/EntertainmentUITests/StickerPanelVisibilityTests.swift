import XCTest
@testable import EntertainmentUI

final class StickerPanelVisibilityTests: XCTestCase {
    func testOnlyAddedHidesFeaturedAndGroupPacksInCommonPanel() {
        XCTAssertFalse(StickerPanelVisibility.showsFeatured(onlyAdded: true, hasItems: true, isLoaded: true))
        XCTAssertFalse(StickerPanelVisibility.showsFeatured(onlyAdded: true, hasItems: false, isLoaded: false))
        XCTAssertFalse(StickerPanelVisibility.showsGroupPack(onlyAdded: true, isCommon: true))
        XCTAssertTrue(StickerPanelVisibility.showsGroupPack(onlyAdded: true, isCommon: false))
    }

    func testDefaultPreservesLoadingAndGroupVisibility() {
        XCTAssertTrue(StickerPanelVisibility.showsFeatured(onlyAdded: false, hasItems: false, isLoaded: false))
        XCTAssertTrue(StickerPanelVisibility.showsFeatured(onlyAdded: false, hasItems: true, isLoaded: true))
        XCTAssertFalse(StickerPanelVisibility.showsFeatured(onlyAdded: false, hasItems: false, isLoaded: true))
        XCTAssertTrue(StickerPanelVisibility.showsGroupPack(onlyAdded: false, isCommon: true))
    }
}
