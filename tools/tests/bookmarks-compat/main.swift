import Foundation
func decode(_ text: String) throws -> LocalMessageBookmarks { try JSONDecoder().decode(LocalMessageBookmarks.self, from: Data(text.utf8)) }
func check(_ value: Bool, _ name: String) { if !value { fatalError(name) } }
let ios = """
{"items":[{"peerId":42,"threadId":9,"messageNamespace":0,"messageId":7,"chatTitle":"Group","snippet":"Hello","tags":["a"],"messageDate":100,"createdAt":200}]}
"""
let mac = """
{"items":[{"id":{"peerId":43,"namespace":0,"messageId":8},"threadId":null,"tags":["b"],"snapshot":null}]}
"""
let mixed = """
{"items":[{"peerId":42,"threadId":9,"messageNamespace":0,"messageId":7,"chatTitle":"Group","snippet":"Hello","tags":["a"],"messageDate":100,"createdAt":200},{"id":{"peerId":43,"namespace":0,"messageId":8},"threadId":null,"tags":["b"],"snapshot":null}]}
"""
check((try? decode(mixed)) == nil, "mixed rejected")
var bookmarks = try decode(ios)
let first = bookmarks.items[0]
check(first.createdAt == 200 && first.snapshot?.snippet == "Hello", "ios fields")
check(bookmarks.upsert(.init(id: first.id, threadId: first.threadId, tags: ["updated"])), "edit")
let next = LocalMessageBookmark(id: .init(peerId: 43, namespace: 0, messageId: 8), threadId: nil, tags: [], snapshot: .init(chatTitle: "A", text: "B", messageDate: 100))
check(bookmarks.upsert(next, now: Date(timeIntervalSince1970: 300)), "add")
let encoded = try JSONEncoder().encode(bookmarks)
let roundtrip = try JSONDecoder().decode(LocalMessageBookmarks.self, from: encoded)
check(roundtrip.items[0].createdAt == 300 && roundtrip.items[1].createdAt == 200 && roundtrip.items[1].snapshot?.chatTitle == "Group", "timestamps")
let entries = (try JSONSerialization.jsonObject(with: encoded) as! [String: Any])["items"] as! [[String: Any]]
check(entries.allSatisfy { $0["peerId"] != nil && $0["id"] == nil }, "ios wire")
let missing = LocalMessageBookmark(id: .init(peerId: 44, namespace: 0, messageId: 9), threadId: nil, tags: [])
check(!bookmarks.upsert(missing), "no invented snapshot")
check(bookmarks.items.count == 2, "failed add no mutation")
var macBookmarks = try decode(mac)
check(macBookmarks.items[0].snapshot == nil && macBookmarks.items[0].createdAt == nil, "mac fields")
macBookmarks.remove(macBookmarks.items[0].id)
check(macBookmarks.items.isEmpty, "remove")
check(try decode("{\"items\":[]}").items.isEmpty, "empty")
print("bookmark compatibility passed")
