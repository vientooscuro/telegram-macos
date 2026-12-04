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
        guard case let .started(firstOperation) = store.begin(scope: "/profile-one/account-one"), case let .started(secondOperation) = store.begin(scope: "/profile-two/account-one") else { return XCTFail("Expected starts") }
        XCTAssertEqual(store.complete(first, scope: "/profile-one/account-one", operation: firstOperation), .saved)
        XCTAssertEqual(store.complete(second, scope: "/profile-two/account-one", operation: secondOperation), .saved)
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
        guard case let .started(oldOperation) = old.begin(scope: "/profile/account") else { return XCTFail("Expected start") }
        XCTAssertEqual(old.load(scope: "/profile/account")?.status, .running)
        let restarted = PanelStickerManualImportStore(defaults: defaults, session: "new-process")
        XCTAssertEqual(restarted.load(scope: "/profile/account")?.status, .interrupted)
        guard case let .started(newOperation) = restarted.begin(scope: "/profile/account") else { return XCTFail("Expected start") }
        let oldResult = PanelStickerManualImportRecord(status: .partial, imported: 23, rejected: 0, unmatched: 0)
        XCTAssertEqual(old.complete(oldResult, scope: "/profile/account", operation: oldOperation), .obsolete)
        XCTAssertEqual(restarted.load(scope: "/profile/account")?.status, .running)
        let result = PanelStickerManualImportRecord(status: .success, imported: 3, rejected: 1, unmatched: 2)
        XCTAssertEqual(restarted.complete(result, scope: "/profile/account", operation: newOperation), .saved)
        XCTAssertEqual(restarted.load(scope: "/profile/account"), result)
    }

    func testNoticeRequiresOriginalAccountAndCurrentOperation() {
        XCTAssertTrue(PanelStickerManualImportStore.shouldPresent(isCurrentAccount: true, operationCurrent: true))
        XCTAssertFalse(PanelStickerManualImportStore.shouldPresent(isCurrentAccount: false, operationCurrent: true))
        XCTAssertFalse(PanelStickerManualImportStore.shouldPresent(isCurrentAccount: true, operationCurrent: false))
    }

    func testSecondStartIsBusyUntilFirstCompletes() throws {
        let suite = "sticker-import-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PanelStickerManualImportStore(defaults: defaults, session: "process")
        for status in [PanelStickerManualImportRecord.Status.success, .failed] {
            guard case let .started(first) = store.begin(scope: "/profile/account") else { return XCTFail("Expected start") }
            XCTAssertEqual(store.begin(scope: "/profile/account"), .busy)
            XCTAssertEqual(store.load(scope: "/profile/account")?.status, .running)
            let result = PanelStickerManualImportRecord(status: status, imported: 3, rejected: 1, unmatched: 2)
            XCTAssertEqual(store.complete(result, scope: "/profile/account", operation: first), .saved)
            XCTAssertEqual(store.load(scope: "/profile/account"), result)
        }
    }

    func testWriteFailureDoesNotPretendToSaveOrReplaceRunning() throws {
        let suite = "sticker-import-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var fail = true
        let store = PanelStickerManualImportStore(defaults: defaults, session: "process", synchronize: { $0.synchronize() && !fail })
        XCTAssertEqual(store.begin(scope: "/profile/account"), .failed)
        XCTAssertNil(store.load(scope: "/profile/account"))
        XCTAssertTrue(store.hasWriteFailure(scope: "/profile/account"))
        fail = false
        guard case let .started(operation) = store.begin(scope: "/profile/account") else { return XCTFail("Expected start") }
        fail = true
        let result = PanelStickerManualImportRecord(status: .success, imported: 1, rejected: 0, unmatched: 0)
        XCTAssertEqual(store.complete(result, scope: "/profile/account", operation: operation), .failed)
        XCTAssertEqual(store.load(scope: "/profile/account")?.status, .running)
        XCTAssertTrue(store.hasWriteFailure(scope: "/profile/account"))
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
