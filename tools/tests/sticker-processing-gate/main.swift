import Foundation
import SwiftSignalKit

let gate = PanelStickerProcessingGate()
let callbacks = DispatchQueue(label: "sticker-gate-test")
let first = DispatchSemaphore(value: 0)
let second = DispatchSemaphore(value: 0)
let cancelled = DispatchSemaphore(value: 0)
let order = Atomic(value: [String]())
let leases = Atomic(value: [PanelStickerProcessingGate.Lease]())
let secondary = gate.acquire(primary: false, callbackQueue: callbacks) { lease in
    _ = order.modify { $0 + ["secondary"] }
    _ = leases.modify { $0 + [lease] }
    second.signal()
}
let canceled = gate.acquire(primary: false, callbackQueue: callbacks) { _ in cancelled.signal() }
let primary = gate.acquire(primary: true, callbackQueue: callbacks) { lease in
    _ = order.modify { $0 + ["primary"] }
    _ = leases.modify { $0 + [lease] }
    first.signal()
}
canceled.dispose()
precondition(first.wait(timeout: .now() + 3) == .success)
precondition(second.wait(timeout: .now() + 0.1) == .timedOut)
precondition(cancelled.wait(timeout: .now() + 0.1) == .timedOut)
precondition(order.with { $0 } == ["primary"])
leases.with { $0[0] }.release()
precondition(second.wait(timeout: .now() + 3) == .success)
precondition(order.with { $0 } == ["primary", "secondary"])
leases.with { $0[1] }.release()
secondary.dispose()
primary.dispose()
print("sticker processing gate checks passed")
