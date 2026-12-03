import Foundation

struct DeletedCatalogClearSelection {
    let epoch: UInt64
    let peers: Set<Int64>
    let through: Int64

    static func prepare(target: String, displayed: Set<Int64>, epoch: UInt64, through: Int64) -> DeletedCatalogClearSelection? {
        let peers: Set<Int64>
        if target == "all" {
            peers = displayed
        } else if let peer = Int64(target), displayed.contains(peer) {
            peers = [peer]
        } else {
            return nil
        }
        guard !peers.isEmpty else { return nil }
        return DeletedCatalogClearSelection(epoch: epoch, peers: peers, through: through)
    }

    func isValid(epoch: UInt64, displayed: Set<Int64>) -> Bool {
        return self.epoch == epoch && peers.isSubset(of: displayed)
    }
}
