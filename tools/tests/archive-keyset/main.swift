import Foundation

func token(_ timestamp: Int64, _ id: Int64, account: Int64 = 42, peer: Int64 = -123) -> String {
    let json = "{\"v\":1,\"a\":\(account),\"p\":\(peer),\"t\":\(timestamp),\"i\":\(id)}"
    return Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
func page(_ json: String) -> DocumentRelayArchivePage? {
    DocumentRelayArchiveParser.parse(Data(json.utf8)).flatMap(DocumentRelayArchiveWire.decode)
}
let firstToken = token(1000000, 10)
let secondToken = token(1000000, 9)
let first = page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":2,"pagination_version":1,"paging":"keyset","scanned_count":2,"next_cursor":"\(firstToken)"}
""")!
precondition(first.acceptsCursor(offset: 0, limit: 2, useKeyset: true, previous: nil, accountId: 42, peerId: -123))
let previous = first.nextCursor!
let second = page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":4,"pagination_version":1,"paging":"keyset","scanned_count":2,"next_cursor":"\(secondToken)"}
""")!
precondition(second.acceptsCursor(offset: 2, limit: 2, useKeyset: true, previous: previous, accountId: 42, peerId: -123))
precondition(!first.acceptsCursor(offset: 0, limit: 2, useKeyset: true, previous: previous, accountId: 42, peerId: -123))
precondition(!second.acceptsCursor(offset: 2, limit: 2, useKeyset: true, previous: previous, accountId: 43, peerId: -123))
let legacy = page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":2}
""")!
precondition(legacy.acceptsCursor(offset: 0, limit: 2, useKeyset: true, previous: nil, accountId: 42, peerId: -123))
precondition(!legacy.acceptsCursor(offset: 0, limit: 2, useKeyset: true, previous: previous, accountId: 42, peerId: -123))
precondition(page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":2,"pagination_version":1,"paging":"keyset","scanned_count":2,"next_cursor":"invalid"}
""") == nil)
print("archive keyset parser and cursor checks passed")

let origin = URL(string: "https://archive.example.invalid")!
let probe = DocumentRelayArchiveRequest.make(origin: origin, token: "fixture", accountId: 42, peer: .group(123), limit: 2, offset: 0, useKeyset: true)!
let probeItems = URLComponents(url: probe.url!, resolvingAgainstBaseURL: false)!.queryItems!
precondition(probeItems.contains { $0.name == "paging" && $0.value == "keyset" })
let resume = DocumentRelayArchiveRequest.make(origin: origin, token: "fixture", accountId: 42, peer: .group(123), limit: 2, offset: 2, useKeyset: true, cursor: previous)!
let resumeItems = URLComponents(url: resume.url!, resolvingAgainstBaseURL: false)!.queryItems!
precondition(resumeItems.contains { $0.name == "cursor" && $0.value == firstToken })
precondition(DocumentRelayArchiveRequest.make(origin: origin, token: "fixture", accountId: 43, peer: .group(123), limit: 2, offset: 2, useKeyset: true, cursor: previous) == nil)

precondition(token(1767225600123456, 40, account: 555, peer: -123) == "eyJ2IjoxLCJhIjo1NTUsInAiOi0xMjMsInQiOjE3NjcyMjU2MDAxMjM0NTYsImkiOjQwfQ")
var pagination = DeletedArchiveLoomLibrary.Pagination()
precondition(pagination.usesKeyset == nil && pagination.nextOffset == 0)
pagination.append(first)
precondition(pagination.usesKeyset == true && pagination.nextOffset == 2 && pagination.nextCursor == previous)
let resumed = pagination
pagination.append(second)
precondition(pagination.nextOffset == 4 && pagination.nextCursor?.token == secondToken)
precondition(resumed.nextOffset == 2 && resumed.nextCursor?.token == firstToken)
pagination.reset()
pagination.append(legacy)
precondition(pagination.usesKeyset == false && pagination.nextOffset == 2 && pagination.nextCursor == nil)
precondition(pagination.reconcileSource(previous: Data([1]), current: Data([2])))
precondition(pagination.usesKeyset == nil && pagination.nextOffset == 0)
