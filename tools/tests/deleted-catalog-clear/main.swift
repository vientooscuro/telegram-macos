import Foundation

let displayed: Set<Int64> = [1, 3]
let all = DeletedCatalogClearSelection.prepare(target: "all", displayed: displayed, epoch: 9, through: 42)!
precondition(all.peers == [1, 3])
precondition(!all.peers.contains(2))
precondition(all.isValid(epoch: 9, displayed: displayed))
precondition(!all.isValid(epoch: 10, displayed: displayed))
precondition(!all.isValid(epoch: 9, displayed: [1]))
precondition(DeletedCatalogClearSelection.prepare(target: "2", displayed: displayed, epoch: 9, through: 42) == nil)
let one = DeletedCatalogClearSelection.prepare(target: "1", displayed: displayed, epoch: 9, through: 42)!
precondition(one.peers == [1])
print("deleted catalog selection tests passed")
