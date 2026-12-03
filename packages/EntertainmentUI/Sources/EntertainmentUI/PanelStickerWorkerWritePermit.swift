import os.lock

enum PanelStickerWorkerWriteError: Error {
    case cancelled
}

final class PanelStickerWorkerWritePermit {
    private var lock = os_unfair_lock_s()
    private var active = true

    var isActive: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return active
    }

    func cancel() {
        os_unfair_lock_lock(&lock)
        active = false
        os_unfair_lock_unlock(&lock)
    }

    func commit(_ body: () throws -> Void) throws {
        os_unfair_lock_lock(&lock)
        let allowed = active
        os_unfair_lock_unlock(&lock)
        guard allowed else { throw PanelStickerWorkerWriteError.cancelled }
        try body()
    }
}
