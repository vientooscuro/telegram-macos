import Foundation
import InAppSettings
import XCTest

final class FolderSelectionPolicyTests: XCTestCase {
    func testVisibilityAndSelectionUseAvailableFolders() {
        let visible = FolderSelectionPolicy.visible([0, 11, 12], hideAll: true, isAll: { $0 == 0 }, isUserFolder: { $0 != 0 })
        XCTAssertEqual(visible, [11, 12])
        XCTAssertEqual(FolderSelectionPolicy.visible([0], hideAll: true, isAll: { $0 == 0 }, isUserFolder: { $0 != 0 }), [0])
        XCTAssertEqual(FolderSelectionPolicy.visible([0, 1_000_000_001], hideAll: true, isAll: { $0 == 0 }, isUserFolder: { $0 != 0 && $0 != 1_000_000_001 }), [0, 1_000_000_001])
        XCTAssertEqual(FolderSelectionPolicy.selected(visible: visible, current: 0, previous: [0, 11, 12], remembered: 12, first: true), 12)
        XCTAssertEqual(FolderSelectionPolicy.selected(visible: visible, current: 12, previous: [0, 11, 12], remembered: nil, first: false), 12)
        XCTAssertEqual(FolderSelectionPolicy.selected(visible: [11], current: 12, previous: visible, remembered: nil, first: false), 11)
        XCTAssertEqual(FolderSelectionPolicy.reordered([0, 11, 12], visible: visible, from: 0, to: 1), [0, 12, 11])
        XCTAssertEqual(FolderSelectionPolicy.reordered([11, 0, 12], visible: visible, from: 0, to: 1), [12, 0, 11])
    }

    func testRememberedFolderIsAccountScoped() throws {
        let suite = "FolderSelectionPolicyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LastChatListFolder.read(accountId: 1, defaults: defaults), 0)
        LastChatListFolder.write(12, accountId: 1, defaults: defaults)
        LastChatListFolder.write(11, accountId: 2, defaults: defaults)
        XCTAssertEqual(LastChatListFolder.read(accountId: 1, defaults: defaults), 12)
        XCTAssertEqual(LastChatListFolder.read(accountId: 2, defaults: defaults), 11)
    }
}
