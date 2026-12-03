import SwiftSignalKit

enum PanelFirstValuePolicy {
    static func apply<Value>(_ signal: Signal<Value?, NoError>, timeout: Double, queue: Queue) -> Signal<Value?, NoError> {
        return signal
        |> filter { $0 != nil }
        |> then(.single(nil))
        |> take(1)
        |> SwiftSignalKit.timeout(timeout, queue: queue, alternate: .single(nil))
    }
}
