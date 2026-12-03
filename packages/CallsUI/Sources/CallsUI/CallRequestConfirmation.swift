import SwiftSignalKit

func gateCallRequest<Value>(isEnabled: Bool, confirm: () -> Signal<Bool, NoError>, request: @escaping () -> Signal<Value, NoError>) -> Signal<Value, NoError> {
    guard isEnabled else { return request() }
    return confirm()
    |> filter { $0 }
    |> take(1)
    |> mapToSignal { _ in request() }
}
