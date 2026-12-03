import Foundation
import SwiftSignalKit

let gate = PanelStickerProcessingGate()
let firstSearch = PanelStickerSemanticSearch()
let firstProvider = BlockingProvider()
let firstWorker = PanelStickerIndexWorker(search: firstSearch, language: "en", activityIdentifier: "org.telegram.sticker-watchdog-first", provider: firstProvider, processingGate: gate)
let firstWaiting = DispatchSemaphore(value: 0)
let watchdogFired = DispatchSemaphore(value: 0)
let firstStates = firstWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { firstWaiting.signal() }
})
firstWorker.setEnabled(true)
precondition(firstWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { result in
    precondition(result == .deferred)
    watchdogFired.signal()
}
precondition(firstProvider.started.wait(timeout: .now() + 5) == .success)
precondition(watchdogFired.wait(timeout: .now() + 5) == .success, "watchdog did not fire")

let secondSearch = PanelStickerSemanticSearch()
let secondProvider = TrackingProvider()
let secondWorker = PanelStickerIndexWorker(search: secondSearch, language: "en", activityIdentifier: "org.telegram.sticker-watchdog-second", provider: secondProvider, processingGate: gate)
let secondWaiting = DispatchSemaphore(value: 0)
let secondStates = secondWorker.state.start(next: { state in
    if state == .paused(.backgroundActivity) { secondWaiting.signal() }
})
secondWorker.setEnabled(true)
precondition(secondWaiting.wait(timeout: .now() + 5) == .success)
precondition(NSBackgroundActivityScheduler.ready.wait(timeout: .now() + 5) == .success)
NSBackgroundActivityScheduler.fire { _ in }
precondition(secondProvider.started.wait(timeout: .now() + 0.2) == .timedOut, "watchdog released the gate before the cancelled model returned")
firstProvider.finish()
precondition(secondProvider.started.wait(timeout: .now() + 5) == .success)
firstWorker.setEnabled(false)
secondWorker.setEnabled(false)
firstStates.dispose()
secondStates.dispose()
print("sticker index watchdog gate check passed")
