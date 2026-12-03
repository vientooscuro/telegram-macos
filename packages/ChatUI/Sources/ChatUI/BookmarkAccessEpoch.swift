struct BookmarkAccessEpoch<Identity: Equatable> {
    private var identity: Identity?
    private var epoch: UInt64 = 0
    private var allowed = false

    mutating func update(identity: Identity, allowed: Bool) {
        if self.identity != identity || self.allowed != allowed {
            epoch &+= 1
            self.identity = identity
            self.allowed = allowed
        }
    }

    mutating func invalidate() {
        epoch &+= 1
        allowed = false
        identity = nil
    }

    func token() -> UInt64? { allowed ? epoch : nil }
    func permits(_ token: UInt64) -> Bool { allowed && token == epoch }
}
