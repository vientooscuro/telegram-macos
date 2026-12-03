func expect(_ actual: DeletedArchivePeerAccess, _ expected: DeletedArchivePeerAccess) {
    precondition(actual == expected)
}
expect(.resolve(permitted: false, peerExists: false, restricted: false), .blocked)
expect(.resolve(permitted: false, peerExists: true, restricted: false), .blocked)
expect(.resolve(permitted: true, peerExists: true, restricted: true), .blocked)
expect(.resolve(permitted: true, peerExists: false, restricted: false), .localOnly)
expect(.resolve(permitted: true, peerExists: true, restricted: false), .available)
precondition(!DeletedArchivePeerAccess.localOnly.canRestore)
precondition(DeletedArchivePeerAccess.available.canRestore)
print("deleted archive peer access tests passed")
