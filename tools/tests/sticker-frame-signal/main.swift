import Foundation
import SwiftSignalKit

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    guard value() else { fatalError(message) }
}

let queue = Queue(name: "sticker-frame-test")
var emptyValues: [Int?] = []
let empty = PanelFirstValuePolicy.apply(Signal<Int?, NoError>.complete(), timeout: 0.2, queue: queue).start(next: { emptyValues.append($0) })
check(emptyValues.count == 1 && emptyValues[0] == nil, "empty completion did not emit nil")
empty.dispose()

var valueValues: [Int?] = []
let value = PanelFirstValuePolicy.apply(Signal<Int?, NoError>.single(7), timeout: 0.2, queue: queue).start(next: { valueValues.append($0) })
check(valueValues.count == 1 && valueValues[0] == 7, "value was missing or duplicated")
value.dispose()

let timedOut = DispatchSemaphore(value: 0)
var timeoutValues: [Int?] = []
let timeout = PanelFirstValuePolicy.apply(Signal<Int?, NoError>.never(), timeout: 0.05, queue: queue).start(next: { item in
    timeoutValues.append(item)
    timedOut.signal()
})
check(timedOut.wait(timeout: .now() + 3) == .success, "timeout did not fire")
check(timeoutValues.count == 1 && timeoutValues[0] == nil, "timeout did not emit nil")
timeout.dispose()

let cancelled = DispatchSemaphore(value: 0)
let cancellation = PanelFirstValuePolicy.apply(Signal<Int?, NoError>.never(), timeout: 0.05, queue: queue).start(next: { _ in cancelled.signal() })
cancellation.dispose()
check(cancelled.wait(timeout: .now() + 0.2) == .timedOut, "cancelled signal delivered a value")
print("sticker frame signal checks passed")
