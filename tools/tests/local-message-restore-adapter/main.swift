import Foundation
import DocumentXPC
import InAppSettings
import TelegramCore

let stage = LocalMessageRestoreStage(account: 1)
let page = DocumentSavedMessagesFilePage(records: [.init(accountPeerId: 1, isSyntheticText: false), .init(accountPeerId: 2, isSyntheticText: true)])
let counts = try LocalMessageArchivePageAdapter.append(page, to: stage, offset: 0, continuation: .start)
precondition(counts.selected == 1 && counts.otherAccounts == 1)
let result = stage.page!
precondition(result.identity.device == 1 && result.identity.inode == 2 && result.identity.size == 42 && result.identity.changedNanoseconds == 6)
precondition(result.fromOffset == 0 && result.nextOffset == 42 && result.fromState == .start && result.nextState == .trailing && result.complete)
let record = result.records[0]
precondition(record.id == "event" && record.accountPeerId == 1 && record.peerId == 7 && record.messageId == 8 && record.namespace == 9 && record.date == 10)
precondition(record.authorId == 11 && record.authorName == "author" && record.text == "text" && record.kind == .edited && record.savedAt == 12 && record.topicId == 13)
precondition(record.mediaPath == "asset.jpg" && record.mediaKind == .photo && record.mediaMimeType == "image/jpeg" && record.mediaEmoji == "e" && record.mediaWidth == 14 && record.mediaHeight == 15 && record.mediaDuration == 16)
precondition(result.syntheticText == [false, true])
let syntheticStage = LocalMessageRestoreStage(account: 1)
_ = try LocalMessageArchivePageAdapter.append(DocumentSavedMessagesFilePage(records: [.init(accountPeerId: 1, isSyntheticText: true)]), to: syntheticStage, offset: 0, continuation: .start)
precondition(syntheticStage.page?.syntheticText == [true])
for invalid in [DocumentSavedMessagesFilePage(records: [], isValid: false)] {
    let fresh = LocalMessageRestoreStage(account: 1)
    do { _ = try LocalMessageArchivePageAdapter.append(invalid, to: fresh, offset: 0, continuation: .start); fatalError("accepted invalid page") } catch {}
    precondition(fresh.page == nil)
}
let finished = DispatchSemaphore(value: 0)
let callbackQueue = DispatchQueue(label: "test.callback")
var calls = 0
let reader = LocalMessageArchiveReader(stage: LocalMessageRestoreStage(account: 1), file: .standardInput, callbackQueue: callbackQueue, isAllowed: { true }, parse: { _, offset, identity, continuation, reply in
    calls += 1
    if calls == 1 {
        precondition(offset == 0 && identity == nil && continuation == .start)
        reply(DocumentSavedMessagesFilePage(records: [], nextOffset: 20, continuation: .record, complete: false))
    } else {
        precondition(calls == 2 && offset == 20 && identity != nil && continuation == .record)
        reply(page)
    }
    return DocumentCancellation()
})
reader.start { result in
    if case let .success(counts) = result { precondition(counts.selected == 1) } else { fatalError("page reader failed") }
    finished.signal()
}
precondition(finished.wait(timeout: .now() + 5) == .success && calls == 2)
let resumedFinished = DispatchSemaphore(value: 0)
let resumedStage = LocalMessageRestoreStage(account: 1)
resumedStage.resumeOffset = 20
let resumedReader = LocalMessageArchiveReader(stage: resumedStage, file: .standardInput, callbackQueue: callbackQueue, isAllowed: { true }, parse: { _, offset, identity, continuation, reply in
    precondition(offset == 20 && identity?.inode == 2 && continuation == .record)
    reply(page)
    return DocumentCancellation()
})
resumedReader.start { result in
    if case .success = result {} else { fatalError("resume failed") }
    resumedFinished.signal()
}
precondition(resumedFinished.wait(timeout: .now() + 5) == .success)
let retainedRequested = DispatchSemaphore(value: 0)
let retainedFinished = DispatchSemaphore(value: 0)
var retainedReply: ((DocumentSavedMessagesFilePage?) -> Void)?
var retainedReader: LocalMessageArchiveReader? = LocalMessageArchiveReader(stage: LocalMessageRestoreStage(account: 1), file: .standardInput, callbackQueue: callbackQueue, isAllowed: { true }, parse: { _, _, _, _, reply in
    retainedReply = reply
    retainedRequested.signal()
    return DocumentCancellation()
})
weak var weakReader = retainedReader
retainedReader!.start { result in
    if case .success = result {} else { fatalError("retained reader failed") }
    retainedFinished.signal()
}
precondition(retainedRequested.wait(timeout: .now() + 5) == .success)
retainedReader = nil
precondition(weakReader != nil)
retainedReply?(page)
precondition(retainedFinished.wait(timeout: .now() + 5) == .success)
let blocked = DispatchSemaphore(value: 0)
let blockedReader = LocalMessageArchiveReader(stage: LocalMessageRestoreStage(account: 1), file: .standardInput, callbackQueue: callbackQueue, isAllowed: { false }, parse: { _, _, _, _, _ in fatalError("unexpected parser call") })
blockedReader.start { result in
    if case .failure(LocalMessageArchiveReader.Failure.accessChanged) = result {} else { fatalError("access was not rejected") }
    blocked.signal()
}
precondition(blocked.wait(timeout: .now() + 5) == .success)
let requested = DispatchSemaphore(value: 0)
let cancelled = DispatchSemaphore(value: 0)
var lateReply: ((DocumentSavedMessagesFilePage?) -> Void)?
var cancellationCallbacks = 0
let cancelledReader = LocalMessageArchiveReader(stage: LocalMessageRestoreStage(account: 1), file: .standardInput, callbackQueue: callbackQueue, isAllowed: { true }, parse: { _, _, _, _, reply in
    lateReply = reply
    requested.signal()
    return DocumentCancellation()
})
cancelledReader.start { result in
    if case .failure(LocalMessageArchiveReader.Failure.cancelled) = result {} else { fatalError("cancellation was not reported") }
    cancellationCallbacks += 1
    cancelled.signal()
}
precondition(requested.wait(timeout: .now() + 5) == .success)
cancelledReader.cancel()
precondition(cancelled.wait(timeout: .now() + 5) == .success)
lateReply?(page)
callbackQueue.sync {}
precondition(cancellationCallbacks == 1)
print("local message archive adapter tests passed")

let selectedFile = URL(fileURLWithPath: "/example/archive/records.json")
let selectedFolder = URL(fileURLWithPath: "/example/archive", isDirectory: true)
precondition(LocalMessageArchivePaths.siblingAttachments(file: selectedFile, authorizedFolder: selectedFolder)?.path == "/example/archive/Saved Attachments")
precondition(LocalMessageArchivePaths.siblingAttachments(file: selectedFile, authorizedFolder: URL(fileURLWithPath: "/example/other")) == nil)
