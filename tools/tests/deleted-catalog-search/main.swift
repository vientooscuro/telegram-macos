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
let first = selection.begin(oldKey)!
let second = selection.begin(DeletedCatalogResultSelection.key(newer))!
var shown = ""
for response in [second, first] where selection.isCurrent(response) { shown = response.record.text }
precondition(shown == "new version")
precondition(!selection.isCurrent(first))
selection.cancel()
precondition(!selection.isCurrent(second))
let third = selection.begin(oldKey)!
selection.replace([newer])
precondition(!selection.isCurrent(third))
precondition(selection.record(for: oldKey) == nil)
var restriction = DeletedCatalogRestrictionTracker<Int>(baseline: [1: false, 2: false])
precondition(!restriction.changed([1: false, 2: false]))
precondition(restriction.changed([1: true, 2: false]))
precondition(!restriction.changed([1: true, 2: false]))
precondition(restriction.changed([1: false, 2: false]))
precondition(deletedCatalogRowMatchesSearch("art", title: "Different", identifier: "42", matchesContent: true))
precondition(!deletedCatalogRowMatchesSearch("art", title: "Different", identifier: "42", matchesContent: false))
precondition(deletedCatalogRowMatchesSearch("fer", title: "Different", identifier: "42", matchesContent: false))
precondition(deletedCatalogRowMatchesSearch("42", title: "Different", identifier: "42", matchesContent: false))
precondition(deletedCatalogRowMatchesSearch("", title: "Different", identifier: "42", matchesContent: false))
print("deleted catalog search state tests passed")
