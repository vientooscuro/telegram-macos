import Foundation

let rev = String(repeating: "a", count: 32)
let other = String(repeating: "b", count: 32)
let json = """
{"archive_scope":"account-v1","messages":[{"message_id":7,"text":"","sender_id":1,"date":"2026-01-01T00:00:00Z","outgoing":false,"media":{"kind":"document","mime_type":"application/pdf","size":12,"revision":"\(rev)"}}],"has_more":false,"next_offset":1}
"""
let page = DocumentRelayArchiveParser.parse(Data(json.utf8)).flatMap(DocumentRelayArchiveWire.decode)!
let media = page.messages.first!.media!
precondition(media.revision == rev)
let origin = URL(string: "https://example.com")!
let req = DocumentRelayArchiveRequest.makeMedia(origin: origin, token: "fixture", accountId: 42, peer: .group(123), messageId: 7, revision: media.revision)!
let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems!
precondition(items.first(where: { $0.name == "revision" })?.value == rev)
precondition(DocumentRelayArchiveRequest.makeMedia(origin: origin, token: "fixture", accountId: 42, peer: .group(123), messageId: 7, revision: "../x") == nil)
precondition(DocumentRelayArchiveMedia.validRevision(rev))
precondition(!DocumentRelayArchiveMedia.validRevision(String(repeating: "a", count: 33)))
precondition(!DocumentRelayArchiveMedia.validRevision(String(repeating: "A", count: 32)))
let legacy = DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 12)
precondition(legacy.revision == nil)
precondition(legacy.cacheIdentitySuffix == "")
precondition(media.cacheIdentitySuffix != legacy.cacheIdentitySuffix)
let next = DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 12, revision: other)
precondition(media.cacheIdentitySuffix != next.cacheIdentitySuffix)
let legacyRequest = DocumentRelayArchiveRequest.makeMedia(origin: origin, token: "fixture", accountId: 42, peer: .group(123), messageId: 7, revision: nil)!
precondition(URLComponents(url: legacyRequest.url!, resolvingAgainstBaseURL: false)!.queryItems!.allSatisfy { $0.name != "revision" })
print("archive media revision tests passed")
let keysetJson = """
{"archive_scope":"account-v1","messages":[{"message_id":7,"text":"","sender_id":1,"date":"2026-01-01T00:00:00Z","outgoing":false,"media":{"kind":"document","mime_type":"application/pdf","size":12,"revision":"\(rev)"}}],"has_more":false,"next_offset":1,"pagination_version":1,"paging":"keyset","scanned_count":1,"next_cursor":null}
"""
let keysetPage = DocumentRelayArchiveParser.parse(Data(keysetJson.utf8)).flatMap(DocumentRelayArchiveWire.decode)!
precondition(keysetPage.paginationVersion == 1 && keysetPage.messages[0].media?.revision == rev)
let badJson = json.replacingOccurrences(of: rev, with: "../invalid")
let badPage = DocumentRelayArchiveParser.parse(Data(badJson.utf8)).flatMap(DocumentRelayArchiveWire.decode)!
precondition(badPage.messages[0].media == nil)
let source = String(repeating: "c", count: 32)
let provenanceJson = json.replacingOccurrences(of: "\"revision\":\"\(rev)\"", with: "\"revision\":\"\(rev)\",\"source\":\"\(source)\",\"generation\":7")
let provenance = DocumentRelayArchiveParser.parse(Data(provenanceJson.utf8)).flatMap(DocumentRelayArchiveWire.decode)!.messages[0].media!
precondition(provenance.source == source && provenance.generation == 7)
precondition(provenance.cacheIdentitySuffix != media.cacheIdentitySuffix)
let provenanceKeysetJson = keysetJson.replacingOccurrences(of: "\"revision\":\"\(rev)\"", with: "\"revision\":\"\(rev)\",\"source\":\"\(source)\",\"generation\":7")
let provenanceKeyset = DocumentRelayArchiveParser.parse(Data(provenanceKeysetJson.utf8)).flatMap(DocumentRelayArchiveWire.decode)!
precondition(provenanceKeyset.paginationVersion == 1 && provenanceKeyset.messages[0].media?.generation == 7)
