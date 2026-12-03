import Foundation
import SwiftSignalKit

final class PanelStickerProcessingGate {
    static let shared = PanelStickerProcessingGate()

    final class Lease {
        private weak var gate: PanelStickerProcessingGate?
        private let id: UUID

        fileprivate init(gate: PanelStickerProcessingGate, id: UUID) {
            self.gate = gate
            self.id = id
        }

        func release() { gate?.release(id) }
        deinit { release() }
    }

    private struct Request {
        let id: UUID
        let primary: Bool
        let callbackQueue: DispatchQueue
        let callback: (Lease) -> Void
    }

    private let queue = DispatchQueue(label: "PanelStickerProcessingGate")
    private var pending: [Request] = []
    private var active: UUID?
    private var drainScheduled = false

    func acquire(primary: Bool, callbackQueue: DispatchQueue, callback: @escaping (Lease) -> Void) -> Disposable {
        let id = UUID()
        queue.sync {
            pending.append(Request(id: id, primary: primary, callbackQueue: callbackQueue, callback: callback))
            scheduleDrain()
        }
        return ActionDisposable { [weak self] in
            self?.queue.async { [weak self] in
                self?.pending.removeAll { $0.id == id }
            }
        }
    }

    private func scheduleDrain() {
        guard active == nil, !pending.isEmpty, !drainScheduled else { return }
        drainScheduled = true
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.drainScheduled = false
            guard self.active == nil, !self.pending.isEmpty else { return }
            let index = self.pending.firstIndex(where: \.primary) ?? 0
            let request = self.pending.remove(at: index)
            self.active = request.id
            let lease = Lease(gate: self, id: request.id)
            request.callbackQueue.async { request.callback(lease) }
        }
    }

    private func release(_ id: UUID) {
        queue.async { [weak self] in
            guard let self, self.active == id else { return }
            self.active = nil
            self.scheduleDrain()
        }
    }
}
