import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

func parse(record: String, version: Int = 1) -> DocumentStickerIndex? {
    let metadata = Data("""
    {"version":\(version),"dimension":1,"modelRevision":1,"rowCount":1,"freeRows":[],"records":[{\(record)}]}
    """.utf8)
    let vectors = Data([0, 0, 128, 63])
    guard let wire = DocumentStickerIndexWire.request(metadata: metadata, vectors: vectors),
          let result = DocumentStickerIndexParser.parse(wire) else { return nil }
    return DocumentWire.decode(DocumentStickerIndex.self, data: result)
}

let base = "\"fileId\":{\"namespace\":5,\"id\":17},\"captionPrimary\":\"кот\",\"captionEnglish\":\"cat\",\"tags\":[\"cat\"],\"revision\":1,\"primaryRow\":0,\"englishRow\":-1"
let index = parse(record: base + ",\"hasText\":true,\"timestamp\":123")!
check(index.records[0].hasText == true, "hasText is lost")
check(index.records[0].timestamp == 123, "timestamp is lost")
let legacy = parse(record: base)!
check(legacy.records[0].hasText == nil, "legacy hasText should be unknown")
check(legacy.records[0].timestamp == nil, "legacy timestamp should be unknown")
check(legacy.records[0].primaryLanguage == nil, "legacy language should be unknown")
let language = parse(record: base + ",\"primaryLanguage\":\"ru\"")!
check(language.records[0].primaryLanguage == "ru", "primary language was lost")
let badLanguage = parse(record: base + ",\"primaryLanguage\":{\"invalid\":true}")!
check(badLanguage.records[0].primaryLanguage == nil, "invalid optional language should be unknown")
check(parse(record: base, version: 2) == nil, "unknown versions must fail")
let mixed = parse(record: base + ",\"hasText\":true,\"timestamp\":\"invalid\"")!
check(mixed.records[0].hasText == true && mixed.records[0].timestamp == nil, "invalid timestamp must not discard a valid flag")
let malformed = parse(record: base + ",\"hasText\":{},\"timestamp\":2147483648")!
check(malformed.records[0].hasText == nil && malformed.records[0].timestamp == nil, "malformed optional values should be unknown")
let nulls = parse(record: base + ",\"hasText\":null,\"timestamp\":null")!
check(nulls.records[0].hasText == nil && nulls.records[0].timestamp == nil, "null optional values should be unknown")
print("sticker index metadata checks passed")
