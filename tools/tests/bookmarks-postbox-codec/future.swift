import Foundation
public struct MediaResourceId {}
func postboxLog(_ value: String) {}
func mdb_cmp_memn(_ lhs: UnsafeMutableRawPointer, _ lhsLength: Int, _ rhs: UnsafeMutableRawPointer, _ rhsLength: Int) -> Int32 {
    let result = memcmp(lhs, rhs, min(lhsLength, rhsLength))
    return result != 0 ? result : (lhsLength == rhsLength ? 0 : (lhsLength < rhsLength ? -1 : 1))
}
struct ForkMessageBookmark: Codable {
    var peerId: Int64; var threadId: Int64?; var messageNamespace: Int32; var messageId: Int32
    var chatTitle: String; var snippet: String; var tags: [String]; var messageDate: Int32; var createdAt: Int32
    var future: String?
}
struct ForkMessageBookmarks: Codable { var items: [ForkMessageBookmark]; var topFuture: String? }
let entry = PreferencesEntry(ForkMessageBookmarks(items: [.init(peerId: 1, threadId: nil, messageNamespace: 0, messageId: 3, chatTitle: "Chat", snippet: "Hi", tags: [], messageDate: 30, createdAt: 40, future: CommandLine.arguments[2] == "record" ? "preserve" : nil)], topFuture: CommandLine.arguments[2] == "top" ? "preserve" : nil))!
try entry.data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
