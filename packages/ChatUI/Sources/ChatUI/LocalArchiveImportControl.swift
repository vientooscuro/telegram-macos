struct LocalArchiveImportControl {
    private(set) var running = false
    private var requestedAgain = false
    private(set) var generation: UInt64 = 0

    mutating func request() -> Bool {
        if running {
            requestedAgain = true
            return false
        }
        running = true
        return true
    }

    mutating func finish(retryPending: Bool) -> Bool {
        guard running else { return false }
        running = false
        let restart = retryPending && requestedAgain
        requestedAgain = false
        return restart
    }

    mutating func cancel() {
        generation &+= 1
        running = false
        requestedAgain = false
    }

    func mayRelease(observers: Int, remoteRunning: Bool) -> Bool {
        observers == 0 && !remoteRunning && !running
    }
}
