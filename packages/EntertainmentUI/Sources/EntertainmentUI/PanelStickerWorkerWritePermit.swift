import os.lock

enum PanelStickerWorkerWriteError: Error {
    case cancelled
}

final class PanelStickerWorkerWritePermit {
    private var lock = os_unfair_lock_s()
    private var active = true

    func cancel() {
        os_unfair_lock_lock(&lock)
        active = false
        os_unfair_lock_unlock(&lock)
    }

    func commit(_ body: () throws -> Void) throws {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard active else { throw PanelStickerWorkerWriteError.cancelled }
        try body()
    }
}
