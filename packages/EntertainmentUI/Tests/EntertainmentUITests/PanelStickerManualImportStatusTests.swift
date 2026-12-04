import Foundation
import XCTest
@testable import EntertainmentUI

final class PanelStickerManualImportStatusTests: XCTestCase {
    func testResultsStayInTheirProfileAndAccountRecord() throws {
        let suite = "sticker-import-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PanelStickerManualImportRecord(status: .partial, imported: 23, rejected: 4, unmatched: 5)
        let second = PanelStickerManualImportRecord(status: .success, imported: 9, rejected: 0, unmatched: 2)
        let store = PanelStickerManualImportStore(defaults: defaults, session: "first-process")
        let firstOperation = store.begin(scope: "/profile-one/account-one")
        let secondOperation = store.begin(scope: "/profile-two/account-one")
        XCTAssertTrue(store.complete(first, scope: "/profile-one/account-one", operation: firstOperation))
        XCTAssertTrue(store.complete(second, scope: "/profile-two/account-one", operation: secondOperation))
        let reopened = PanelStickerManualImportStore(defaults: defaults)
        XCTAssertEqual(reopened.load(scope: "/profile-one/account-one"), first)
        XCTAssertEqual(reopened.load(scope: "/profile-two/account-one"), second)
        XCTAssertNil(reopened.load(scope: "/profile-one/new-account-one"))
    }

    func testRestartShowsInterruptedAndOlderCompletionCannotOverwriteNewOperation() throws {
        let suite = "sticker-import-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = PanelStickerManualImportStore(defaults: defaults, session: "old-process")
        let oldOperation = old.begin(scope: "/profile/account")
        XCTAssertEqual(old.load(scope: "/profile/account")?.status, .running)
        let restarted = PanelStickerManualImportStore(defaults: defaults, session: "new-process")
        XCTAssertEqual(restarted.load(scope: "/profile/account")?.status, .interrupted)
        let newOperation = restarted.begin(scope: "/profile/account")
        let oldResult = PanelStickerManualImportRecord(status: .partial, imported: 23, rejected: 0, unmatched: 0)
        XCTAssertFalse(old.complete(oldResult, scope: "/profile/account", operation: oldOperation))
        XCTAssertEqual(restarted.load(scope: "/profile/account")?.status, .running)
        let result = PanelStickerManualImportRecord(status: .success, imported: 3, rejected: 1, unmatched: 2)
        XCTAssertTrue(restarted.complete(result, scope: "/profile/account", operation: newOperation))
        XCTAssertEqual(restarted.load(scope: "/profile/account"), result)
    }

    func testNoticeRequiresOriginalAccountAndCurrentOperation() {
        XCTAssertTrue(PanelStickerManualImportStore.shouldNotify(completed: true, origin: 1, active: 1))
        XCTAssertFalse(PanelStickerManualImportStore.shouldNotify(completed: true, origin: 1, active: 2))
        XCTAssertFalse(PanelStickerManualImportStore.shouldNotify(completed: false, origin: 1, active: 1))
    }

    func testStatusSelectionPreservesFailuresAndCounts() {
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 2, rejected: 3, unmatched: 4, completed: false, truncated: false, uncertain: false, cancelled: false, modelUnavailable: false), .init(status: .partial, imported: 2, rejected: 3, unmatched: 4))
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 0, rejected: 3, unmatched: 4, completed: true, truncated: false, uncertain: false, cancelled: false, modelUnavailable: false).status, .success)
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 0, rejected: 0, unmatched: 0, completed: false, truncated: false, uncertain: false, cancelled: false, modelUnavailable: false).status, .failed)
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 2, rejected: 0, unmatched: 0, completed: false, truncated: false, uncertain: true, cancelled: false, modelUnavailable: false).status, .uncertain)
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 2, rejected: 0, unmatched: 0, completed: false, truncated: false, uncertain: false, cancelled: true, modelUnavailable: false).status, .partial)
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 0, rejected: 0, unmatched: 0, completed: false, truncated: true, uncertain: false, cancelled: false, modelUnavailable: false).status, .truncated)
        XCTAssertEqual(PanelStickerManualImportRecord.make(imported: 2, rejected: 0, unmatched: 0, completed: false, truncated: false, uncertain: false, cancelled: false, modelUnavailable: true).status, .modelUnavailable)
    }
}
