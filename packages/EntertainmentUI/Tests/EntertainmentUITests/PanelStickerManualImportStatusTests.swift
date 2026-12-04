import Foundation
import XCTest
@testable import EntertainmentUI

final class PanelStickerManualImportStatusTests: XCTestCase {
    func testResultsSurviveNewStoreAndStayPerAccount() throws {
        let suite = "sticker-import-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PanelStickerManualImportRecord(status: .partial, imported: 23, rejected: 4, unmatched: 5)
        let second = PanelStickerManualImportRecord(status: .success, imported: 9, rejected: 0, unmatched: 2)
        PanelStickerManualImportStore(defaults: defaults).save(first, account: 1)
        PanelStickerManualImportStore(defaults: defaults).save(second, account: 2)
        let reopened = PanelStickerManualImportStore(defaults: defaults)
        XCTAssertEqual(reopened.load(account: 1), first)
        XCTAssertEqual(reopened.load(account: 2), second)
        XCTAssertNil(reopened.load(account: 3))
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
