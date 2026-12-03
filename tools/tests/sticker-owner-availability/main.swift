import Foundation
import SwiftSignalKit

final class Account {}
final class Owner {
    let account: Account
    init(_ account: Account) { self.account = account }
}

let registry = PanelStickerAccountOwnerRegistry<Owner>()
let oldAccount = Account()
let newAccount = Account()
var oldOwner: Owner? = registry.acquire(scope: "/profile", identity: oldAccount) { Owner(oldAccount) }
let conflict = DispatchSemaphore(value: 0)
let resolved = DispatchSemaphore(value: 0)
let events = Atomic(value: [String]())
let queue = Queue(name: "sticker-owner-availability-test")
let signal = PanelStickerOwnerAvailability.observe(queue: queue, retryDelay: 0.01) {
    registry.acquire(scope: "/profile", identity: newAccount) { Owner(newAccount) }
}
var acquired: Owner?
let observer = signal.start(next: { owner in
    if let owner {
        acquired = owner
        _ = events.modify { $0 + ["ready"] }
        resolved.signal()
    } else {
        _ = events.modify { $0 + ["busy"] }
        conflict.signal()
    }
})
precondition(conflict.wait(timeout: .now() + 3) == .success)
oldOwner = nil
precondition(resolved.wait(timeout: .now() + 3) == .success)
precondition(events.with { $0 } == ["busy", "ready"])
precondition(acquired?.account === newAccount)
observer.dispose()

let cancelledRegistry = PanelStickerAccountOwnerRegistry<Owner>()
var cancelledOld: Owner? = cancelledRegistry.acquire(scope: "/cancelled", identity: oldAccount) { Owner(oldAccount) }
let cancellationConflict = DispatchSemaphore(value: 0)
let unexpectedReady = DispatchSemaphore(value: 0)
let cancellation = PanelStickerOwnerAvailability.observe(queue: queue, retryDelay: 0.01) {
    cancelledRegistry.acquire(scope: "/cancelled", identity: newAccount) { Owner(newAccount) }
}.start(next: { owner in
    if owner == nil { cancellationConflict.signal() } else { unexpectedReady.signal() }
})
precondition(cancellationConflict.wait(timeout: .now() + 3) == .success)
cancellation.dispose()
cancelledOld = nil
precondition(unexpectedReady.wait(timeout: .now() + 0.1) == .timedOut)
print("sticker owner availability checks passed")
