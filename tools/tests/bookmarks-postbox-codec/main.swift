import Foundation
public struct MediaResourceId {}
func postboxLog(_ value: String) {}
func mdb_cmp_memn(_ lhs: UnsafeMutableRawPointer, _ lhsLength: Int, _ rhs: UnsafeMutableRawPointer, _ rhsLength: Int) -> Int32 {
    let result = memcmp(lhs, rhs, min(lhsLength, rhsLength))
    return result != 0 ? result : (lhsLength == rhsLength ? 0 : (lhsLength < rhsLength ? -1 : 1))
}
func check(_ b: Bool, _ s: String) { if !b { fatalError(s) } }
let source = ForkMessageBookmarks(items: [ForkMessageBookmark(peerId: 1, threadId: nil, messageNamespace: 0, messageId: 3, chatTitle: "Chat", snippet: "Hi", tags: ["x"], messageDate: 30, createdAt: 40)])
let original = PreferencesEntry(source)!
let decoded = original.get(ForkMessageBookmarks.self)!
let canonical = PreferencesEntry(decoded)!
check(canonical.data == original.data, "canonical iOS")
let compat = original.get(LocalMessageBookmarks.self)!
check(compat.items[0].createdAt == 40 && compat.items[0].snapshot?.snippet == "Hi", "flat decode")
check(PreferencesEntry(compat)!.data != original.data, "type hashes differ")
var changed = compat
let item = changed.items[0]
check(changed.upsert(.init(id: item.id, threadId: item.threadId, tags: ["new"])), "change")
let newEntry = PreferencesEntry(ForkMessageBookmarks(changed)!)!
check(newEntry.get(ForkMessageBookmarks.self)?.items[0].createdAt == 40, "iOS result")
let emptyIOS = PreferencesEntry(ForkMessageBookmarks(items: []))!
var emptyLocal = emptyIOS.get(LocalMessageBookmarks.self)!
emptyLocal.preferIOSForEmpty()
let firstIOS = LocalMessageBookmark(id: .init(peerId: 8, namespace: 0, messageId: 10), threadId: nil, tags: [], snapshot: .init(chatTitle: "Test", text: "Text", messageDate: 5))
check(emptyLocal.upsert(firstIOS, now: Date(timeIntervalSince1970: 123)), "empty iOS add")
let firstEntry = PreferencesEntry(ForkMessageBookmarks(emptyLocal)!)!
check(firstEntry.get(ForkMessageBookmarks.self)?.items.first?.createdAt == 123, "empty iOS result")
var local = LocalMessageBookmarks()
check(local.upsert(.init(id: .init(peerId: 3, namespace: 0, messageId: 4), threadId: nil, tags: ["tag"], snapshot: .init(chatTitle: "Name", text: "Text", messageDate: 5))), "mac insert")
let macEntry = PreferencesEntry(local)!
let macRoundtrip = macEntry.get(LocalMessageBookmarks.self)!
check(PreferencesEntry(macRoundtrip)!.data == macEntry.data, "canonical mac")
struct NewForkBookmark: Codable {
    let peerId: Int64; let threadId: Int64?; let messageNamespace: Int32; let messageId: Int32
    let chatTitle: String; let snippet: String; let tags: [String]; let messageDate: Int32; let createdAt: Int32
    let future: String
}
struct NewForkBookmarks: Codable { let items: [NewForkBookmark] }
let future = PreferencesEntry(NewForkBookmarks(items: [.init(peerId: 1, threadId: nil, messageNamespace: 0, messageId: 3, chatTitle: "Chat", snippet: "Hi", tags: [], messageDate: 30, createdAt: 40, future: "preserve")]))!
let futureIOS = future.get(ForkMessageBookmarks.self)!
check(PreferencesEntry(futureIOS)!.data != future.data, "unknown iOS field rejected by byte comparison")
let futureMac = future.get(LocalMessageBookmarks.self)!
check(PreferencesEntry(futureMac)!.data != future.data, "unknown field rejected by mac byte comparison")
for filename in CommandLine.arguments.dropFirst().prefix(2) {
    let futureExact = PreferencesEntry(data: try Data(contentsOf: URL(fileURLWithPath: filename)))
    let known = futureExact.get(ForkMessageBookmarks.self)!
    check(PreferencesEntry(known)!.data != futureExact.data, "same type hash unknown field rejected")
    let knownMac = futureExact.get(LocalMessageBookmarks.self)!
    check(PreferencesEntry(knownMac)!.data != futureExact.data, "same type hash unknown field rejected for mac")
}
print("bookmark Postbox codec passed")

let entry: PreferencesEntry? = nil
let iosSource = entry?.get(ForkMessageBookmarks.self)
BOOKMARK_IS_IOS_EXPRESSION
var fromMissing = entry?.get(LocalMessageBookmarks.self) ?? LocalMessageBookmarks()
if isIOS { fromMissing.preferIOSForEmpty() }
check(!fromMissing.upsert(.init(id: .init(peerId: 77, namespace: 0, messageId: 91), threadId: nil, tags: [])), "missing data cannot be invented")
check(fromMissing.upsert(.init(id: .init(peerId: 77, namespace: 0, messageId: 91), threadId: 6, tags: ["x"], snapshot: .init(chatTitle: "Chat", text: "Body", messageDate: 55)), now: Date(timeIntervalSince1970: 123)), "insert into absent entry")
let created = isIOS ? PreferencesEntry(ForkMessageBookmarks(fromMissing)!)! : PreferencesEntry(fromMissing)!
try created.data.write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
