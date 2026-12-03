import Foundation

var gate = InstantPasscodeVisibility()
precondition(InstantPasscodeVisibility.isSystemUI(bundleIdentifier: "com.apple.controlcenter"))
precondition(InstantPasscodeVisibility.isSystemUI(bundleIdentifier: "com.apple.SecurityAgent"))
precondition(!InstantPasscodeVisibility.isSystemUI(bundleIdentifier: "com.apple.finder"))
precondition(!InstantPasscodeVisibility.isSystemUI(bundleIdentifier: "com.example.menuapp"))
precondition(!InstantPasscodeVisibility.isSystemUI(bundleIdentifier: "com.apple.exampleapp"))
precondition(!gate.update(visible: false, enabled: true))
precondition(!gate.update(visible: true, enabled: true))
precondition(gate.update(visible: false, enabled: true))
gate.becameActive()
precondition(!gate.activatedOther(isInteractive: true, isSystemUI: true, enabled: true))
precondition(gate.activatedOther(isInteractive: true, isSystemUI: false, enabled: true))
precondition(!gate.activatedOther(isInteractive: true, isSystemUI: false, enabled: true))
gate.becameActive()
precondition(!gate.activatedOther(isInteractive: true, isSystemUI: false, enabled: false))
gate.becameActive()
precondition(!gate.activatedOther(isInteractive: false, isSystemUI: false, enabled: true))
precondition(!gate.activatedOther(isInteractive: true, isSystemUI: true, enabled: true))
precondition(gate.activatedOther(isInteractive: true, isSystemUI: false, enabled: true))
precondition(!gate.update(visible: false, enabled: true))
precondition(!gate.update(visible: true, enabled: false))
precondition(!gate.update(visible: false, enabled: false))
precondition(!gate.update(visible: false, enabled: true))
precondition(!gate.update(visible: true, enabled: true))
precondition(gate.update(visible: false, enabled: true))
let field = DocumentSettingsBackupField(rawValue: "instantPasscodeLock")!
precondition(field.accepts(.flag(true)))
precondition(field.accepts(.flag(false)))
precondition(!field.accepts(.text("true")))
print("instant passcode visibility passed")

let presentations = InstantPasscodeWindowGate()
var shown: [String] = []
var locked = false
let delayedChatReady = { presentations.perform(locked: locked) { shown.append("chat") } }
let delayedAccountReady = { presentations.perform(locked: locked) { shown.append("account") } }
locked = true
delayedChatReady()
delayedAccountReady()
precondition(shown.isEmpty, "Ready windows must remain hidden while locked")
locked = false
presentations.unlocked()
precondition(shown == ["chat", "account"], "Every pending window must appear after unlock")
presentations.unlocked()
precondition(shown.count == 2, "Unlock must not present a window twice")

let pendingLock = InstantPasscodeWindowGate()
let publishedLockState = false
var windowShownBeforeLockResult = false
let request = pendingLock.beginRequest()
pendingLock.perform(locked: publishedLockState) { windowShownBeforeLockResult = true }
precondition(!windowShownBeforeLockResult, "A ready window must wait for an outstanding lock request")
pendingLock.resolve(request, accepted: true, locked: false)
precondition(!windowShownBeforeLockResult)
pendingLock.published(locked: true)
precondition(!windowShownBeforeLockResult)
pendingLock.published(locked: false)
precondition(windowShownBeforeLockResult)

let rejectedLock = InstantPasscodeWindowGate()
let stale = rejectedLock.beginRequest()
let latest = rejectedLock.beginRequest()
var shownAfterRejection = false
rejectedLock.perform(locked: false) { shownAfterRejection = true }
rejectedLock.resolve(stale, accepted: false, locked: false)
precondition(!shownAfterRejection)
rejectedLock.resolve(latest, accepted: false, locked: false)
precondition(shownAfterRejection)

let reentrantGate = InstantPasscodeWindowGate()
let firstRequest = reentrantGate.beginRequest()
var secondRequest: UInt64?
var shownAfterReentrantRequest = false
reentrantGate.perform(locked: false) { secondRequest = reentrantGate.beginRequest() }
reentrantGate.perform(locked: false) { shownAfterReentrantRequest = true }
reentrantGate.resolve(firstRequest, accepted: false, locked: false)
precondition(!shownAfterReentrantRequest)
reentrantGate.resolve(secondRequest!, accepted: false, locked: false)
precondition(shownAfterReentrantRequest)
