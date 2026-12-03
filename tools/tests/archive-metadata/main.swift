import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ reason: String) {
    if !condition() { fatalError(reason) }
}

func page(_ metadata: String) -> Data {
    Data("""
    {"archive_scope":"account-v1","messages":[{"message_id":9,"text":"A😀B","sender_id":42,"date":"2026-01-01T00:00:00Z","outgoing":false,"metadata":\(metadata)}],"has_more":false,"next_offset":1}
    """.utf8)
}

let valid = """
{"v":1,"thread_id":7,"reply_to_message_id":8,"grouped_id":123,"entities":[{"type":"bold","offset":1,"length":2},{"type":"text_url","offset":3,"length":1,"url":"https://example.com"}],"forward":{"date":100,"source_peer":{"kind":"channel","id":11},"source_message_id":4,"signature":"Author"}}
"""
guard let data = DocumentRelayArchiveParser.parse(page(valid)), let parsed = DocumentRelayArchiveWire.decode(data), let metadata = parsed.messages.first?.metadata else { fatalError("valid metadata missing") }
expect(metadata.threadId == 7 && metadata.groupedId == 123 && metadata.replyToMessageId == 8, "message context")
expect(metadata.entities?.count == 2 && metadata.forward?.sourcePeer?.kind == "channel", "entities and forward")
for invalid in ["{\"v\":2}", "{\"v\":1,\"entities\":[{\"type\":\"bold\",\"offset\":2,\"length\":1}]}", "{\"v\":1,\"entities\":[{\"type\":\"bold\",\"offset\":3,\"length\":9}]}", "{\"v\":1,\"forward\":{\"date\":100,\"source_message_id\":1}}"] {
    guard let bytes = DocumentRelayArchiveParser.parse(page(invalid)), let parsed = DocumentRelayArchiveWire.decode(bytes) else { fatalError("invalid metadata dropped message") }
    expect(parsed.messages.first?.text == "A😀B" && parsed.messages.first?.metadata?.incomplete == true, "invalid metadata not reported")
    expect(parsed.messages.first?.metadata?.entities == nil, "invalid entities accepted")
}
print("archive metadata tests passed")

let slashes = String(repeating: "/", count: 1800)
let longMetadata = "{\"v\":1,\"incomplete\":true,\"entities\":[{\"type\":\"text_url\",\"offset\":0,\"length\":1,\"url\":\"" + slashes + "\"},{\"type\":\"text_url\",\"offset\":3,\"length\":1,\"url\":\"" + slashes + "\"}]}"
guard let longBytes = DocumentRelayArchiveParser.parse(page(longMetadata)), let longPage = DocumentRelayArchiveWire.decode(longBytes), let long = longPage.messages.first?.metadata else { fatalError("valid slash metadata lost") }
expect(long.incomplete == true && long.entities?.count == 2, "incomplete flag or slash urls lost")
