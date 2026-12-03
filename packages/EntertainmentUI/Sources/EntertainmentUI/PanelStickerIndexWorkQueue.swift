import Foundation

struct PanelStickerIndexWorkQueue<Id: Hashable> {
    private var known: Set<Id>?
    private(set) var fresh = Set<Id>()
    private(set) var skipped = Set<Id>()
    private(set) var pending: [Id] = []
    private var renderFailures: [Id: Int] = [:]

    mutating func update(snapshot: [Id], indexed: Set<Id>) {
        let current = Set(snapshot)
        skipped.formIntersection(current)
        if let known {
            fresh.formUnion(current.subtracting(known))
            fresh.formIntersection(current)
            self.known = known.union(current)
        } else if !current.isEmpty {
            known = current
        }
        var seen = Set<Id>()
        let items = snapshot.filter { seen.insert($0).inserted && !indexed.contains($0) && !skipped.contains($0) }
        pending = items.filter { fresh.contains($0) } + items.filter { !fresh.contains($0) }
    }

    func next(isBackground: Bool, foregroundAllowed: Bool) -> Id? {
        if isBackground { return pending.first }
        return foregroundAllowed ? pending.first(where: { fresh.contains($0) }) : nil
    }

    mutating func renderFailed(_ id: Id) -> Bool {
        let attempts = (renderFailures[id] ?? 0) + 1
        if attempts >= 3 {
            renderFailures[id] = nil
            finish(id, indexed: false)
            return true
        }
        renderFailures[id] = attempts
        pending.removeAll { $0 == id }
        pending.append(id)
        return false
    }

    mutating func finish(_ id: Id, indexed: Bool) {
        pending.removeAll { $0 == id }
        fresh.remove(id)
        renderFailures[id] = nil
        if indexed { skipped.remove(id) } else { skipped.insert(id) }
    }
}
