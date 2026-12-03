import Foundation
import TelegramCore

func record(_ id: String, _ text: String) -> MessageSavingRecord {
    .init(id: id, accountPeerId: 1, peerId: 2, messageId: 7, date: 1, text: text)
}
let old = record("old", "old version")
let newer = record("new", "new version")
var selection = DeletedCatalogResultSelection()
selection.replace([old, newer])
let oldKey = DeletedCatalogResultSelection.key(old)
precondition(selection.record(for: oldKey)?.text == "old version")
selection.replace([newer])
precondition(selection.record(for: oldKey) == nil)
var restriction = DeletedCatalogRestrictionTracker<Int>(baseline: [1: false, 2: false])
precondition(!restriction.changed([1: false, 2: false]))
precondition(restriction.changed([1: true, 2: false]))
precondition(!restriction.changed([1: true, 2: false]))
precondition(restriction.changed([1: false, 2: false]))
print("deleted catalog search state tests passed")
