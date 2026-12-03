import Foundation
func check(_ value: Bool) { if !value { fatalError("epoch mismatch") } }
var state = BookmarkAccessEpoch<String>()
state.update(identity: "account A unlocked", allowed: true)
let first = state.token()!
state.update(identity: "account A unlocked", allowed: true)
check(state.permits(first))
state.update(identity: "account A locked", allowed: false)
state.update(identity: "account A unlocked", allowed: true)
check(!state.permits(first))
let second = state.token()!
state.update(identity: "account B unlocked", allowed: false)
state.update(identity: "account A unlocked", allowed: true)
check(!state.permits(second))
let third = state.token()!
state.invalidate()
state.update(identity: "account A unlocked", allowed: true)
check(!state.permits(third))
print("bookmark access epoch passed")
let queue = DispatchQueue(label: "bookmark.queued-transaction")
let blocked = DispatchSemaphore(value: 0)
let completed = DispatchSemaphore(value: 0)
let mutex = DispatchSemaphore(value: 1)
var queuedState = BookmarkAccessEpoch<String>()
queuedState.update(identity: "unlocked", allowed: true)
let queuedToken = queuedState.token()!
var wrote = false
queue.async {
    blocked.wait()
    mutex.wait()
    if queuedState.permits(queuedToken) { wrote = true }
    mutex.signal()
    completed.signal()
}
mutex.wait()
queuedState.update(identity: "locked", allowed: false)
queuedState.update(identity: "unlocked", allowed: true)
mutex.signal()
blocked.signal()
completed.wait()
check(!wrote)
print("queued stale bookmark transaction rejected")
