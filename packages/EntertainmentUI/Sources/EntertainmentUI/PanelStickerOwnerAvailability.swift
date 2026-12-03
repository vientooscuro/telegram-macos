import SwiftSignalKit

enum PanelStickerOwnerAvailability {
    static func observe<Owner>(queue: Queue, retryDelay: Double, acquire: @escaping () -> Owner?) -> Signal<Owner?, NoError> {
        return Signal { subscriber in
            let cancelled = Atomic(value: false)
            var reportedConflict = false
            func attempt() {
                guard !cancelled.with({ $0 }) else { return }
                if let owner = acquire() {
                    subscriber.putNext(owner)
                    subscriber.putCompletion()
                } else {
                    if !reportedConflict {
                        reportedConflict = true
                        subscriber.putNext(nil)
                    }
                    queue.after(retryDelay, attempt)
                }
            }
            queue.async(attempt)
            return ActionDisposable { _ = cancelled.swap(true) }
        }
    }
}
