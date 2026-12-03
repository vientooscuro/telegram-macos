struct RecentChatsEpoch<Identity: Equatable> {
    private var identity: Identity?
    private var value: UInt64 = 0
    private var allowed = false

    mutating func update(identity: Identity, allowed: Bool) {
        if self.identity != identity || self.allowed != allowed {
            value &+= 1
            self.identity = identity
            self.allowed = allowed
        }
    }

    var revision: UInt64 { value }
    func token() -> UInt64? { allowed ? value : nil }
    func permits(_ token: UInt64) -> Bool { allowed && value == token }
    func permits(_ token: UInt64, where predicate: (Identity) -> Bool) -> Bool {
        guard allowed, value == token, let identity else { return false }
        return predicate(identity)
    }
}
