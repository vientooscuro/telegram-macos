import Foundation
import SwiftSignalKit

precondition(PanelStickerLanguagePolicy.relation(stored: "en_US", current: "en-us") == .matching)
precondition(PanelStickerLanguagePolicy.relation(stored: "ru", current: "uk") == .different)
precondition(PanelStickerLanguagePolicy.relation(stored: nil, current: "ru") == .unknown)

let search = PanelStickerSemanticSearch()
let worker = PanelStickerIndexWorker(search: search, language: "en", activityIdentifier: "org.telegram.sticker-test")
let waiting = DispatchSemaphore(value: 0)
let finished = DispatchSemaphore(value: 0)
let disabled = DispatchSemaphore(value: 0)
let states = Atomic(value: [PanelStickerIndexWorkerState]())
let disposable = worker.state.start(next: { state in
    _ = states.modify { $0 + [state] }
    if state == .paused(.backgroundActivity) { waiting.signal() }
    if state == .disabled { disabled.signal() }
})
_ = disabled.wait(timeout: .now() + 1)
worker.setEnabled(true)
precondition(waiting.wait(timeout: .now() + 5) == .success, "backlog did not wait for background activity")
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
precondition(search.saved.with { $0.isEmpty }, "backlog ran before scheduled activity")
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .finished)
    finished.signal()
}
let backgroundResult = finished.wait(timeout: .now() + 5)
if backgroundResult != .success { fputs("worker states: \(states.with { $0 })\n", stderr) }
precondition(backgroundResult == .success, "background activity did not complete")
precondition(search.saved.with { $0.count == 1 && $0[0].id.id == 2 }, "worker did not persist the missing sticker")
worker.setEnabled(false)
precondition(disabled.wait(timeout: .now() + 5) == .success, "worker did not stop")
disposable.dispose()

let cancelledSearch = PanelStickerSemanticSearch()
_ = cancelledSearch.holdWrites.swap(true)
let cancelledWorker = PanelStickerIndexWorker(search: cancelledSearch, language: "en", activityIdentifier: "org.telegram.sticker-cancelled-write")
let cancelledWaiting = DispatchSemaphore(value: 0)
let cancelledDisabled = DispatchSemaphore(value: 0)
let cancelledStates = cancelledWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { cancelledWaiting.signal() }
    if state == .disabled { cancelledDisabled.signal() }
})
_ = cancelledDisabled.wait(timeout: .now() + 1)
cancelledWorker.setEnabled(true)
precondition(cancelledWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { _ in }
precondition(cancelledSearch.writeRequested.wait(timeout: .now() + 5) == .success)
cancelledWorker.setEnabled(false)
precondition(cancelledDisabled.wait(timeout: .now() + 5) == .success)
cancelledSearch.heldWrite.swap(nil)?()
precondition(cancelledSearch.saved.with { $0.isEmpty }, "stopped worker committed an in-flight write")
cancelledStates.dispose()

let importSearch = PanelStickerSemanticSearch()
_ = importSearch.holdFrames.swap(true)
let importWorker = PanelStickerIndexWorker(search: importSearch, language: "en", activityIdentifier: "org.telegram.sticker-import-test")
let importWaiting = DispatchSemaphore(value: 0)
let importFinished = DispatchSemaphore(value: 0)
let importDisposable = importWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { importWaiting.signal() }
})
importWorker.setEnabled(true)
precondition(importWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .finished)
    importFinished.signal()
}
precondition(importSearch.frameRequested.wait(timeout: .now() + 5) == .success)
_ = importSearch.importedRecords.swap([FakeRecord(revision: 1, fileId: StickerRankFileId(namespace: 1, id: 2))])
importSearch.imported.set(1)
precondition(importFinished.wait(timeout: .now() + 5) == .success, "import did not rebuild the queue")
importSearch.framePipe.putNext(nil)
precondition(importSearch.saved.with { $0.isEmpty }, "worker overwrote a newly imported description")
importWorker.setEnabled(false)
importDisposable.dispose()

let migrationSearch = PanelStickerSemanticSearch()
_ = migrationSearch.indexDimension.swap(0)
_ = migrationSearch.indexModelRevision.swap(0)
let model = FakeEmbedder()
model.dimension = 0
model.modelRevision = 0
let migrationWorker = PanelStickerIndexWorker(search: migrationSearch, language: "en", activityIdentifier: "org.telegram.sticker-migration-test", embedder: model)
let modelMissing = DispatchSemaphore(value: 0)
let migrationFinished = DispatchSemaphore(value: 0)
let migrationDisposable = migrationWorker.state.start(next: { state in
    if state == .unavailable(.modelNotReady) { modelMissing.signal() }
})
migrationWorker.setEnabled(true)
precondition(modelMissing.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
precondition(migrationSearch.replacements.with { $0 } == 0 && migrationSearch.indexDimension.with { $0 } == 0)
model.dimension = 2
model.modelRevision = 1
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .finished)
    migrationFinished.signal()
}
precondition(migrationFinished.wait(timeout: .now() + 5) == .success, "worker did not migrate after the model became available")
precondition(migrationSearch.replacements.with { $0 } == 1 && migrationSearch.indexDimension.with { $0 } == 2)
precondition(migrationSearch.saved.with { $0.count == 1 && $0[0].id.id == 2 })
migrationWorker.setEnabled(false)
migrationDisposable.dispose()

let powerSearch = PanelStickerSemanticSearch()
let external = Atomic(value: false)
let powerWorker = PanelStickerIndexWorker(search: powerSearch, language: "en", activityIdentifier: "org.telegram.sticker-power-test", externalPower: { external.with { $0 } }, powerPollInterval: 0.1)
let powerWaiting = DispatchSemaphore(value: 0)
let powerDeferred = DispatchSemaphore(value: 0)
let powerFinished = DispatchSemaphore(value: 0)
let powerDisposable = powerWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { powerWaiting.signal() }
})
powerWorker.setEnabled(true)
precondition(powerWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .deferred)
    powerDeferred.signal()
}
precondition(powerDeferred.wait(timeout: .now() + 5) == .success)
precondition(powerSearch.saved.with { $0.isEmpty }, "worker indexed on battery")
_ = external.swap(true)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success, "worker did not reschedule after external power returned")
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .finished)
    powerFinished.signal()
}
precondition(powerFinished.wait(timeout: .now() + 5) == .success)
precondition(powerSearch.saved.with { $0.count == 1 })
powerWorker.setEnabled(false)
powerDisposable.dispose()

let sharedGate = PanelStickerProcessingGate()
let slowSearch = PanelStickerSemanticSearch()
let slowProvider = BlockingProvider()
let slowWorker = PanelStickerIndexWorker(search: slowSearch, language: "en", activityIdentifier: "org.telegram.sticker-slow-test", provider: slowProvider, processingGate: sharedGate)
let slowWaiting = DispatchSemaphore(value: 0)
let slowStopped = DispatchSemaphore(value: 0)
let slowStates = slowWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { slowWaiting.signal() }
    if state == .disabled { slowStopped.signal() }
})
_ = slowStopped.wait(timeout: .now() + 1)
slowWorker.setEnabled(true)
precondition(slowWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { _ in }
precondition(slowProvider.started.wait(timeout: .now() + 5) == .success)
slowWorker.setEnabled(false)
precondition(slowStopped.wait(timeout: .now() + 5) == .success)

let nextSearch = PanelStickerSemanticSearch()
let nextProvider = TrackingProvider()
let nextWorker = PanelStickerIndexWorker(search: nextSearch, language: "en", activityIdentifier: "org.telegram.sticker-next-test", provider: nextProvider, processingGate: sharedGate)
let nextWaiting = DispatchSemaphore(value: 0)
let nextFinished = DispatchSemaphore(value: 0)
let nextStates = nextWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { nextWaiting.signal() }
})
nextWorker.setEnabled(true)
precondition(nextWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .finished)
    nextFinished.signal()
}
precondition(nextProvider.started.wait(timeout: .now() + 0.2) == .timedOut, "another account started while cancelled model was still running")
slowProvider.finish()
precondition(nextProvider.started.wait(timeout: .now() + 5) == .success)
precondition(nextFinished.wait(timeout: .now() + 5) == .success)
nextWorker.setEnabled(false)
slowStates.dispose()
nextStates.dispose()

let languageSearch = PanelStickerSemanticSearch()
let languageProvider = BlockingProvider()
let languageWorker = PanelStickerIndexWorker(search: languageSearch, language: "en", activityIdentifier: "org.telegram.sticker-language-test", provider: languageProvider, processingGate: PanelStickerProcessingGate())
let languageWaiting = DispatchSemaphore(value: 0)
let languageDone = DispatchSemaphore(value: 0)
let languageMismatch = DispatchSemaphore(value: 0)
let languageStates = languageWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { languageWaiting.signal() }
    if state == .paused(.languageMismatch) { languageMismatch.signal() }
})
languageWorker.setEnabled(true)
precondition(languageWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { _ in languageDone.signal() }
precondition(languageProvider.started.wait(timeout: .now() + 5) == .success)
languageWorker.setLanguage("ru")
languageProvider.finish()
precondition(languageDone.wait(timeout: .now() + 5) == .success)
precondition(languageSearch.saved.with { $0.count == 1 && $0[0].primaryLanguage == "en" }, "language of an in-flight description was relabeled")
precondition(languageMismatch.wait(timeout: .now() + 5) == .success, "language mismatch was not reported")
let moreFiles = (1...3).map { TelegramMediaFile(fileId: MediaId(namespace: 1, id: Int64($0))) }
languageSearch.collectionValue.set(PanelStickerCollectionSnapshot(files: moreFiles, mayBeTruncated: false))
precondition(languageWaiting.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { _ in languageDone.signal() }
precondition(languageProvider.started.wait(timeout: .now() + 5) == .success)
languageProvider.finish()
precondition(languageDone.wait(timeout: .now() + 5) == .success)
precondition(languageSearch.saved.with { $0.count == 2 && $0[1].primaryLanguage == "ru" }, "new description used an obsolete language")
languageWorker.setEnabled(false)
languageStates.dispose()
func verifyImportKeepsGateUntilModelReturns() {
    let gate = PanelStickerProcessingGate()
    let firstSearch = PanelStickerSemanticSearch()
    let firstProvider = BlockingProvider()
    let firstWorker = PanelStickerIndexWorker(search: firstSearch, language: "en", activityIdentifier: "org.telegram.sticker-import-gate-first", provider: firstProvider, processingGate: gate)
    let firstWaiting = DispatchSemaphore(value: 0)
    let imported = DispatchSemaphore(value: 0)
    let firstStates = firstWorker.state.start(next: { state in
        if state == .paused(.backgroundActivity) { firstWaiting.signal() }
    })
    firstWorker.setEnabled(true)
    precondition(firstWaiting.wait(timeout: .now() + 5) == .success)
    precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
    NSBackgroundActivityScheduler.fire { _ in imported.signal() }
    precondition(firstProvider.started.wait(timeout: .now() + 5) == .success)
    _ = firstSearch.importedRecords.swap([FakeRecord(revision: 1, fileId: StickerRankFileId(namespace: 1, id: 2))])
    firstSearch.imported.set(1)
    precondition(imported.wait(timeout: .now() + 5) == .success, "import was not processed")

    let secondSearch = PanelStickerSemanticSearch()
    let secondProvider = TrackingProvider()
    let secondWorker = PanelStickerIndexWorker(search: secondSearch, language: "en", activityIdentifier: "org.telegram.sticker-import-gate-second", provider: secondProvider, processingGate: gate)
    let secondWaiting = DispatchSemaphore(value: 0)
    let secondDone = DispatchSemaphore(value: 0)
    let secondStates = secondWorker.state.start(next: { state in
        if state == .paused(.backgroundActivity) { secondWaiting.signal() }
    })
    secondWorker.setEnabled(true)
    precondition(secondWaiting.wait(timeout: .now() + 5) == .success)
    precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
    NSBackgroundActivityScheduler.fire { _ in secondDone.signal() }
    precondition(secondProvider.started.wait(timeout: .now() + 0.2) == .timedOut, "import released the gate while the cancelled model was still running")
    firstProvider.finish()
    precondition(secondProvider.started.wait(timeout: .now() + 5) == .success)
    precondition(secondDone.wait(timeout: .now() + 5) == .success)
    firstWorker.setEnabled(false)
    secondWorker.setEnabled(false)
    firstStates.dispose()
    secondStates.dispose()
}

verifyImportKeepsGateUntilModelReturns()

print("sticker index worker checks passed")
