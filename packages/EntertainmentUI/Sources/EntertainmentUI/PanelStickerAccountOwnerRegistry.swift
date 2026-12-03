import Foundation

final class PanelStickerAccountOwnerRegistry<Owner: AnyObject> {
    private final class Entry {
        weak var identity: AnyObject?
        weak var owner: Owner?

        init(identity: AnyObject, owner: Owner) {
            self.identity = identity
            self.owner = owner
        }
    }

    private let queue = DispatchQueue(label: "PanelStickerAccountOwnerRegistry")
    private var entries: [String: Entry] = [:]

    func acquire(scope: String, identity: AnyObject, create: () -> Owner) -> Owner? {
        queue.sync {
            entries = entries.filter { $0.value.owner != nil && $0.value.identity != nil }
            if let entry = entries[scope], let owner = entry.owner {
                return entry.identity === identity ? owner : nil
            }
            let owner = create()
            entries[scope] = Entry(identity: identity, owner: owner)
            return owner
        }
    }
}
