import Foundation

final class Account {}
final class Owner {
    let account: Account
    private let queue = DispatchQueue(label: "sticker-owner-test-state")
    private var values: Set<Int> = []
    init(account: Account) { self.account = account }
    func insert(_ value: Int) { queue.sync { _ = values.insert(value) } }
    var count: Int { queue.sync { values.count } }
}

let registry = PanelStickerAccountOwnerRegistry<Owner>()
let account = Account()
let other = Account()
let collector = DispatchQueue(label: "sticker-owner-test-collector")
let workers = DispatchQueue(label: "sticker-owner-test-workers", attributes: .concurrent)
let group = DispatchGroup()
var owners: [Owner] = []
var created = 0
for number in 0..<200 {
    group.enter()
    workers.async {
        let owner = registry.acquire(scope: "/profile/one", identity: account) {
            created += 1
            return Owner(account: account)
        }!
        owner.insert(number)
        collector.sync { owners.append(owner) }
        group.leave()
    }
}
precondition(group.wait(timeout: .now() + 5) == .success)
precondition(created == 1 && owners.count == 200)
precondition(owners.allSatisfy { $0 === owners[0] })
precondition(owners[0].count == 200)
precondition(registry.acquire(scope: "/profile/one", identity: other) { Owner(account: other) } == nil)
let isolated = registry.acquire(scope: "/profile/two", identity: other) { Owner(account: other) }!
precondition(isolated.account === other)
weak var old = owners[0]
owners.removeAll()
precondition(old == nil)
let replacement = registry.acquire(scope: "/profile/one", identity: other) { Owner(account: other) }!
precondition(replacement.account === other)

let leaseRegistry = PanelStickerAccountOwnerRegistry<Owner>()
let leaseAccount = Account()
let waitingAccount = Account()
var leaseOwner: Owner? = leaseRegistry.acquire(scope: "/profile/lease", identity: leaseAccount) { Owner(account: leaseAccount) }
let started = DispatchSemaphore(value: 0)
let release = DispatchSemaphore(value: 0)
let finished = DispatchSemaphore(value: 0)
workers.async { [leasedOwner = leaseOwner!] in
    started.signal()
    release.wait()
    leasedOwner.insert(1)
    finished.signal()
}
precondition(started.wait(timeout: .now() + 5) == .success)
leaseOwner = nil
precondition(leaseRegistry.acquire(scope: "/profile/lease", identity: waitingAccount) { Owner(account: waitingAccount) } == nil)
release.signal()
precondition(finished.wait(timeout: .now() + 5) == .success)
print("sticker account owner checks passed")
