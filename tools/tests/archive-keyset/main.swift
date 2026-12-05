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
let metadataPage = page("""
{"archive_scope":"account-v1","messages":[{"message_id":10,"text":"Hello","sender_id":42,"date":"2026-01-01T00:00:00Z","outgoing":false,"metadata":{"v":1,"thread_id":7}}],"has_more":true,"next_offset":1,"pagination_version":1,"paging":"keyset","scanned_count":1,"next_cursor":"\(firstToken)"}
""")!
precondition(metadataPage.messages.first?.metadata?.threadId == 7)
precondition(metadataPage.messages.first?.text == "Hello")
precondition(metadataPage.paginationVersion == 1 && metadataPage.scannedCount == 1)
precondition(metadataPage.hasMore && metadataPage.nextOffset == 1 && metadataPage.nextCursor?.token == firstToken)
precondition(metadataPage.acceptsCursor(offset: 0, limit: 1, useKeyset: true, previous: nil, accountId: 42, peerId: -123))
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
let invalidMedia = page("""
{"archive_scope":"account-v1","messages":[{"message_id":1,"text":"text","date":"2026-01-01T00:00:00Z","outgoing":false,"media":{"kind":"unknown","mime_type":"application/octet-stream","size":1}}],"has_more":false,"next_offset":1}
""")!
precondition(invalidMedia.messages[0].media == nil && invalidMedia.messages[0].mediaUnsupported)
let mixedMedia = page("""
{"archive_scope":"account-v1","messages":[{"message_id":1,"text":"","date":"2026-01-01T00:00:00Z","outgoing":false,"media":{"kind":"unknown","mime_type":"application/octet-stream","size":1}},{"message_id":2,"text":"","date":"2026-01-01T00:00:00Z","outgoing":false,"media":{"kind":"photo","mime_type":"image/jpeg","size":10}},{"message_id":3,"text":"none","date":"2026-01-01T00:00:00Z","outgoing":false,"media":null}],"has_more":false,"next_offset":3}
""")!
precondition(mixedMedia.messages[0].mediaUnsupported)
precondition(!mixedMedia.messages[1].mediaUnsupported && mixedMedia.messages[1].media != nil)
precondition(!mixedMedia.messages[2].mediaUnsupported && mixedMedia.messages[2].media == nil)

let shortKeyset = page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":3,"pagination_version":1,"paging":"keyset","scanned_count":1,"next_cursor":"\(secondToken)"}
""")!
precondition(shortKeyset.acceptsCursor(offset: 2, limit: 32, useKeyset: true, previous: previous, accountId: 42, peerId: -123, allowShortPages: true))
let shortLegacy = page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":3}
""")!
precondition(shortLegacy.acceptsCursor(offset: 2, limit: 32, useKeyset: true, previous: nil, accountId: 42, peerId: -123, allowShortPages: true))
let zeroLegacy = page("""
{"archive_scope":"account-v1","messages":[],"has_more":true,"next_offset":2}
""")!
precondition(!zeroLegacy.acceptsCursor(offset: 2, limit: 32, useKeyset: true, previous: nil, accountId: 42, peerId: -123, allowShortPages: true))
precondition(!shortKeyset.acceptsCursor(offset: 2, limit: 32, useKeyset: true, previous: shortKeyset.nextCursor, accountId: 42, peerId: -123, allowShortPages: true))

let incompletePage = page("""
{"archive_scope":"account-v1","messages":[{"message_id":1,"text":"A","date":"2026-01-01T00:00:00Z","outgoing":false,"metadata":{"v":1,"incomplete":true}}],"has_more":false,"next_offset":1}
""")!
var incompletePagination = DeletedArchiveLoomLibrary.Pagination()
incompletePagination.append(incompletePage)
precondition(incompletePagination.hasIncompleteMetadata)
let restoredPreview = incompletePagination
precondition(restoredPreview.hasIncompleteMetadata)
incompletePagination.reset()
precondition(!incompletePagination.hasIncompleteMetadata)

precondition(!shortKeyset.acceptsCursor(offset: 2, limit: 32, useKeyset: true, previous: previous, accountId: 42, peerId: -123))
precondition(!shortLegacy.acceptsCursor(offset: 2, limit: 32, useKeyset: true, previous: nil, accountId: 42, peerId: -123))
let negotiated = DocumentRelayArchiveRequest.make(origin: origin, token: "fixture", accountId: 42, peer: .group(123), limit: 32, offset: 0, useKeyset: true, allowShortPages: true)!
precondition(URLComponents(url: negotiated.url!, resolvingAgainstBaseURL: false)!.queryItems!.contains { $0.name == "short_page" && $0.value == "1" })
precondition(!probeItems.contains { $0.name == "short_page" })
var cappedPreview = DeletedArchiveLoomLibrary.Pagination()
let firstTwoHundred = (1...200).map { DocumentRelayArchiveMessage(messageId: Int32($0), text: "a", senderId: nil, date: 1, outgoing: false) }
cappedPreview.append(.init(messages: firstTwoHundred, hasMore: true, nextOffset: 200))
let lateIncomplete = DocumentRelayArchiveMessage(messageId: 201, text: "A", senderId: nil, date: 1, outgoing: false, metadata: incompletePage.messages[0].metadata)
cappedPreview.append(.init(messages: [lateIncomplete], hasMore: false, nextOffset: 201))
precondition(cappedPreview.messages.count == 200 && cappedPreview.hasIncompleteMetadata)
let reopenedCappedPreview = cappedPreview
precondition(reopenedCappedPreview.hasIncompleteMetadata)
let missingMediaDescriptor = page("""
{"archive_scope":"account-v1","messages":[{"message_id":201,"text":"","date":"2026-01-01T00:00:00Z","outgoing":false,"media":{}}],"has_more":false,"next_offset":201}
""")!
precondition(missingMediaDescriptor.messages[0].mediaUnsupported && missingMediaDescriptor.messages[0].media == nil)
var unsupportedPreview = DeletedArchiveLoomLibrary.Pagination()
unsupportedPreview.append(.init(messages: firstTwoHundred, hasMore: true, nextOffset: 200))
unsupportedPreview.append(missingMediaDescriptor)
precondition(unsupportedPreview.messages.count == 200 && unsupportedPreview.hasUnsupportedMedia)
let reopenedUnsupportedPreview = unsupportedPreview
precondition(reopenedUnsupportedPreview.hasUnsupportedMedia)
unsupportedPreview.reset()
precondition(!unsupportedPreview.hasUnsupportedMedia)
