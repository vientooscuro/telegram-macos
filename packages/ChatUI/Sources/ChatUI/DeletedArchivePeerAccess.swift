enum DeletedArchivePeerAccess: Equatable {
    case blocked
    case localOnly
    case available

    static func resolve(permitted: Bool, peerExists: Bool, restricted: Bool) -> Self {
        guard permitted, !restricted else { return .blocked }
        return peerExists ? .available : .localOnly
    }

    var canRestore: Bool { self == .available }
}
