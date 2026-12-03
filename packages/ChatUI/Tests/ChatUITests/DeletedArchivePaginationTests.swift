import DocumentXPC
import XCTest
@testable import ChatUI

final class DeletedArchivePaginationTests: XCTestCase {
    func testAppendingPagesPreservesOrderAndDeduplicatesOverlaps() {
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        XCTAssertEqual(pagination.nextOffset, 0)
        XCTAssertFalse(pagination.hasMore)

        pagination.append(.init(messages: [message(5), message(4)], hasMore: true, nextOffset: 50))
        XCTAssertEqual(pagination.nextOffset, 50)
        XCTAssertTrue(pagination.hasMore)

        pagination.append(.init(messages: [], hasMore: true, nextOffset: 100))
        XCTAssertEqual(pagination.nextOffset, 100)
        XCTAssertEqual(pagination.messages.map(\.messageId), [5, 4])

        pagination.append(.init(messages: [message(4), message(3)], hasMore: false, nextOffset: 102))
        XCTAssertEqual(pagination.messages.map(\.messageId), [5, 4, 3])
        XCTAssertNil(pagination.nextOffset)
        XCTAssertFalse(pagination.hasMore)
    }

    func testClearingAccessDiscardsRowsAndRestartsPaging() {
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        pagination.append(.init(messages: [message(17)], hasMore: true, nextOffset: 50))

        pagination.reset()
        XCTAssertTrue(pagination.messages.isEmpty)
        XCTAssertFalse(pagination.hasLoaded)
        XCTAssertEqual(pagination.nextOffset, 0)

        pagination.append(.init(messages: [message(17)], hasMore: false, nextOffset: 1))
        XCTAssertEqual(pagination.messages.map(\.messageId), [17])
    }

    func testPagesKeepCursorWhileBoundingVisibleRows() {
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        pagination.append(.init(messages: (1...200).map { message(Int32($0)) }, hasMore: true, nextOffset: 200))
        pagination.append(.init(messages: (201...400).map { message(Int32($0)) }, hasMore: true, nextOffset: 400))
        XCTAssertEqual(pagination.messages.count, 200)
        XCTAssertEqual(pagination.nextOffset, 400)
        pagination.append(.init(messages: [], hasMore: false, nextOffset: 400))
        XCTAssertFalse(pagination.hasMore)
    }

    func testRetriesResetAfterSuccessAndStopAfterLimit() {
        var run = DeletedArchiveLoomLibrary.RunControl()
        XCTAssertTrue(run.start())
        XCTAssertTrue(run.retry())
        XCTAssertTrue(run.retry())
        XCTAssertTrue(run.accepted(hasMore: true))
        XCTAssertEqual(run.retries, 0)
        XCTAssertTrue(run.retry())
        XCTAssertTrue(run.retry())
        XCTAssertFalse(run.retry())
        XCTAssertFalse(run.running)
    }

    func testCancellationStopsPendingContinuationAndAllowsRestart() {
        var run = DeletedArchiveLoomLibrary.RunControl()
        XCTAssertTrue(run.start())
        XCTAssertFalse(run.start())
        run.cancel()
        XCTAssertFalse(run.retry())
        XCTAssertFalse(run.accepted(hasMore: true))
        XCTAssertTrue(run.start())
        for _ in 0..<49 { XCTAssertTrue(run.accepted(hasMore: true)) }
        XCTAssertFalse(run.accepted(hasMore: true))
        XCTAssertTrue(run.start())
        XCTAssertTrue(run.accepted(hasMore: true))
        XCTAssertFalse(run.accepted(hasMore: false))
    }

    func testReopeningSharesRunAndOtherAccountsAndPeersAreIndependent() {
        final class RunBox { var run = DeletedArchiveLoomLibrary.RunControl() }
        struct Key: Hashable { let account: Int; let peer: Int }
        let store = DeletedArchiveLoomLibrary.SessionStore<Key, RunBox>()
        let key = Key(account: 1, peer: 2)
        let first = store.item(for: key) { RunBox() }
        XCTAssertTrue(first.run.start())
        let reopened = store.item(for: key) { XCTFail("Reopening recreated the run"); return RunBox() }
        XCTAssertTrue(first === reopened)
        XCTAssertTrue(reopened.run.running)
        let otherAccount = store.item(for: Key(account: 2, peer: 2)) { RunBox() }
        let otherPeer = store.item(for: Key(account: 1, peer: 3)) { RunBox() }
        XCTAssertTrue(otherAccount.run.start())
        XCTAssertTrue(otherPeer.run.start())
        reopened.run.cancel()
        XCTAssertTrue(otherAccount.run.running)
        XCTAssertTrue(otherPeer.run.running)
        store.remove(key, item: first, offset: 0)
        let stillRetained = store.item(for: key) { XCTFail("Live screen lost its run"); return RunBox() }
        XCTAssertTrue(stillRetained === first)
    }

    func testIncompleteOrFailedMediaDoesNotAdvancePage() {
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        let page = DocumentRelayArchivePage(messages: [], hasMore: true, nextOffset: 200)
        var cancelled = DeletedArchiveRelayMediaQueue.Batch(ids: [1, 2])
        XCTAssertNil(cancelled.finish(id: 1, success: true))
        XCTAssertEqual(pagination.nextOffset, 0)
        var retried = DeletedArchiveRelayMediaQueue.Batch(ids: [1, 2])
        XCTAssertNil(retried.finish(id: 1, success: true))
        XCTAssertEqual(retried.finish(id: 2, success: false), false)
        XCTAssertEqual(pagination.nextOffset, 0)
        var completed = DeletedArchiveRelayMediaQueue.Batch(ids: [1, 2])
        XCTAssertNil(completed.finish(id: 2, success: true))
        if completed.finish(id: 1, success: true) == true { pagination.append(page) }
        XCTAssertEqual(pagination.nextOffset, 200)
    }

    func testEvictingIdleSessionPreservesCursorWithoutRetainingIt() {
        final class Item {}
        let store = DeletedArchiveLoomLibrary.SessionStore<Int, Item>()
        var item: Item? = store.item(for: 1) { Item() }
        weak var weakItem = item
        let source = Data([1])
        let preview = DeletedArchiveLoomLibrary.Snapshot(pagination: .init(offset: 200), scanned: 200, found: 0, source: source)
        store.remove(1, item: item!, offset: 200, source: source, preview: preview)
        item = nil
        XCTAssertNil(weakItem)
        XCTAssertEqual(store.offset(for: 1), 200)
        let replacement = store.item(for: 1) { Item() }
        XCTAssertNotNil(replacement)
        XCTAssertEqual(DeletedArchiveLoomLibrary.Pagination(offset: store.offset(for: 1)).nextOffset, 200)
    }

    func testFinishedSessionReopensAtStartForRefresh() {
        final class Item {}
        let store = DeletedArchiveLoomLibrary.SessionStore<Int, Item>()
        let item = store.item(for: 1) { Item() }
        store.remove(1, item: item, offset: nil)
        var pagination = DeletedArchiveLoomLibrary.Pagination(offset: store.offset(for: 1) ?? 0)
        XCTAssertEqual(pagination.nextOffset, 0)
        pagination.append(.init(messages: [message(12)], hasMore: false, nextOffset: 1))
        XCTAssertEqual(pagination.messages.map(\.messageId), [12])
    }

    func testFinishedPreviewAndProgressSurviveReleaseWithBoundedIsolation() {
        final class Item {}
        struct Key: Hashable { let account: Int; let peer: Int }
        let store = DeletedArchiveLoomLibrary.SessionStore<Key, Item>()
        let firstKey = Key(account: 1, peer: 2)
        let source = Data([1, 2, 3])
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        pagination.append(.init(messages: [message(12)], hasMore: false, nextOffset: 42))
        let preview = DeletedArchiveLoomLibrary.Snapshot(pagination: pagination, scanned: 42, found: 1, source: source)
        var item: Item? = store.item(for: firstKey) { Item() }
        weak var oldItem = item
        store.remove(firstKey, item: item!, offset: nil, source: source, preview: preview)
        item = nil
        XCTAssertNil(oldItem)
        let reopened = store.preview(for: firstKey)
        XCTAssertEqual(reopened?.pagination.messages.map(\.messageId), [12])
        XCTAssertNil(reopened?.pagination.nextOffset)
        XCTAssertEqual(reopened?.scanned, 42)
        XCTAssertEqual(reopened?.found, 1)
        XCTAssertTrue(reopened?.matches(source: source) == true)
        XCTAssertFalse(reopened?.matches(source: Data([9])) == true)
        XCTAssertNil(store.preview(for: Key(account: 2, peer: 2)))
        XCTAssertNil(store.preview(for: Key(account: 1, peer: 3)))

        for id in 3...6 {
            let key = Key(account: 1, peer: id)
            let item = store.item(for: key) { Item() }
            store.remove(key, item: item, offset: nil, source: source, preview: preview)
        }
        XCTAssertNil(store.preview(for: firstKey))
        XCTAssertNotNil(store.preview(for: Key(account: 1, peer: 6)))
    }

    func testEvictedOrClearedPartialPreviewRestartsFromFirstPage() {
        final class Item {}
        let store = DeletedArchiveLoomLibrary.SessionStore<Int, Item>()
        let source = Data([1])
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        pagination.append(.init(messages: [message(12)], hasMore: true, nextOffset: 200))
        let preview = DeletedArchiveLoomLibrary.Snapshot(pagination: pagination, scanned: 200, found: 1, source: source)
        for key in 1...5 {
            let item = store.item(for: key) { Item() }
            store.remove(key, item: item, offset: 200, source: source, preview: preview)
        }
        XCTAssertNil(store.preview(for: 1))
        XCTAssertEqual(store.offset(for: 1), 0)
        XCTAssertFalse(DeletedArchiveLoomLibrary.Pagination(offset: store.offset(for: 1)).hasLoaded)
        var refreshed = DeletedArchiveLoomLibrary.Pagination(offset: store.offset(for: 1))
        refreshed.append(.init(messages: [message(12)], hasMore: true, nextOffset: 200))
        XCTAssertEqual(refreshed.messages.map(\.messageId), [12])
        XCTAssertEqual(refreshed.nextOffset, 200)
        store.clearPreviews()
        XCTAssertNil(store.preview(for: 5))
        XCTAssertEqual(store.offset(for: 5), 0)
        XCTAssertNil(store.source(for: 5))
        let blocked = store.item(for: 6) { Item() }
        store.remove(6, item: blocked, offset: 200, source: source, preview: preview, allowed: false)
        XCTAssertNil(store.preview(for: 6))
        XCTAssertEqual(store.offset(for: 6), 0)
        XCTAssertNil(store.source(for: 6))
    }

    func testAccountChangeInvalidatesPendingCacheWrite() {
        final class Item {}
        let store = DeletedArchiveLoomLibrary.SessionStore<Int, Item>()
        let source = Data([1])
        var pagination = DeletedArchiveLoomLibrary.Pagination()
        pagination.append(.init(messages: [message(12)], hasMore: true, nextOffset: 200))
        let preview = DeletedArchiveLoomLibrary.Snapshot(pagination: pagination, scanned: 200, found: 1, source: source)
        let old = store.item(for: 1) { Item() }
        let oldGeneration = store.generation
        store.clearPreviews()
        store.remove(1, item: old, offset: 200, source: source, preview: preview, generation: oldGeneration)
        XCTAssertNil(store.preview(for: 1))
        XCTAssertEqual(store.offset(for: 1), 0)
        XCTAssertNil(store.source(for: 1))
        let current = store.item(for: 2) { Item() }
        store.remove(2, item: current, offset: 200, source: source, preview: preview, generation: store.generation)
        XCTAssertNotNil(store.preview(for: 2))
    }

    func testSourceChangesInvalidateCursorWithoutKeepingToken() {
        let first = DeletedArchiveLoomLibrary.sourceIdentity(origin: URL(string: "https://one.invalid")!, token: "fixture-a")
        let same = DeletedArchiveLoomLibrary.sourceIdentity(origin: URL(string: "https://one.invalid")!, token: "fixture-a")
        let otherOrigin = DeletedArchiveLoomLibrary.sourceIdentity(origin: URL(string: "https://two.invalid")!, token: "fixture-a")
        let otherToken = DeletedArchiveLoomLibrary.sourceIdentity(origin: URL(string: "https://one.invalid")!, token: "fixture-b")
        XCTAssertFalse(DeletedArchiveLoomLibrary.needsCursorReset(previous: first, current: same))
        XCTAssertTrue(DeletedArchiveLoomLibrary.needsCursorReset(previous: first, current: otherOrigin))
        XCTAssertTrue(DeletedArchiveLoomLibrary.needsCursorReset(previous: first, current: otherToken))
        XCTAssertNil(first.range(of: Data("fixture-a".utf8)))
        var pagination = DeletedArchiveLoomLibrary.Pagination(offset: 200)
        XCTAssertFalse(pagination.reconcileSource(previous: first, current: same))
        XCTAssertEqual(pagination.nextOffset, 200)
        XCTAssertTrue(pagination.reconcileSource(previous: first, current: otherOrigin))
        XCTAssertEqual(pagination.nextOffset, 0)
    }

    private func message(_ id: Int32) -> DocumentRelayArchiveMessage {
        return .init(messageId: id, text: "Fixture", senderId: nil, date: id + 1, outgoing: false)
    }
}
