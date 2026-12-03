import Foundation

struct IOSIndex: Decodable { let records: [StickerIndexRecord] }

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    guard value() else { fatalError(message) }
}

func parse(metadata: Data, vectors: Data) -> DocumentStickerIndex? {
    guard let wire = DocumentStickerIndexWire.request(metadata: metadata, vectors: vectors),
          let data = DocumentStickerIndexParser.parse(wire) else { return nil }
    return DocumentWire.decode(DocumentStickerIndex.self, data: data)
}

let id = StickerRankFileId(namespace: 5, id: 17)
let description = StickerDescription(captionPrimary: "кот", captionEnglish: "cat", tags: ["cat"], hasText: true)
var builder = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 1, existing: nil)
try builder.upsert(id: id, description: description, timestamp: 123, primary: [0.6, 0.8], english: [1, 0], primaryLanguage: "ru")
var snapshot = try builder.snapshot()
let first = parse(metadata: snapshot.metadata, vectors: snapshot.vectors)!
let iosIndex = try JSONDecoder().decode(IOSIndex.self, from: snapshot.metadata)
check(iosIndex.records.first?.fileId == id, "new metadata is incompatible with iOS v1")
check(first.records.count == 1 && first.records[0].hasText == true && first.records[0].timestamp == 123, "missing metadata")
check(first.records[0].primaryLanguage == "ru", "primary language lost")
check(first.rowCount == 2 && snapshot.vectors.count == 16, "invalid vectors")
builder = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 1, existing: first)
try builder.upsert(id: id, description: description, timestamp: 124, primary: [0, 1], english: nil)
snapshot = try builder.snapshot()
let second = parse(metadata: snapshot.metadata, vectors: snapshot.vectors)!
check(second.rowCount == 1 && second.records[0].englishRow == -1 && second.records[0].timestamp == 124, "replacement must compact old vectors")
do {
    try builder.upsert(id: id, description: description, timestamp: 125, primary: [.nan, 1], english: nil)
    fatalError("nonfinite vector accepted")
} catch PanelStickerIndexBuilderError.invalidRecord {}
snapshot = try builder.snapshot()
check(parse(metadata: snapshot.metadata, vectors: snapshot.vectors)!.records[0].timestamp == 124, "rejected update changed the index")
do {
    _ = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 2, existing: second)
    fatalError("incompatible model accepted")
} catch PanelStickerIndexBuilderError.incompatibleModel {}
var bounded = try PanelStickerIndexBuilder(dimension: 0, modelRevision: 0, existing: nil)
for value in 0..<12000 {
    try bounded.upsert(id: StickerRankFileId(namespace: 5, id: Int64(value)), description: description, timestamp: 123, primary: nil, english: nil)
}
do {
    try bounded.upsert(id: StickerRankFileId(namespace: 5, id: 12000), description: description, timestamp: 123, primary: nil, english: nil)
    fatalError("record limit accepted")
} catch PanelStickerIndexBuilderError.indexTooLarge {}
let boundedSnapshot = try bounded.snapshot()
check(parse(metadata: boundedSnapshot.metadata, vectors: boundedSnapshot.vectors)!.records.count == 12000, "limit failure lost records")
var lexical = try PanelStickerIndexBuilder(dimension: 0, modelRevision: 0, existing: nil)
try lexical.upsert(id: id, description: description, timestamp: 234, primary: nil, english: nil, primaryLanguage: "ru")
let original = try lexical.snapshot()
let oldIndex = parse(metadata: original.metadata, vectors: original.vectors)!
let header = PanelStickerPageHeader(oldIndex)
let catalog = try PanelStickerPageCatalog(pages: [header])
let catalogUpdate = PanelStickerIndexUpdate(id: id, description: description, primaryLanguage: "ru", timestamp: 235, primary: nil, english: nil)
let catalogPages = try catalog.pagesToUpdate([catalogUpdate], includeLast: true)
check(catalogPages == [0], "metadata catalog did not locate the affected page")
let mutationPlan = try PanelStickerPageMutationPlan(catalog: catalog, updates: [catalogUpdate])
check(mutationPlan.byPage[0]?.count == 1 && mutationPlan.initial.isEmpty, "metadata mutation plan lost the update")
do {
    _ = try PanelStickerPageCatalog(pages: [header, header])
    fatalError("metadata catalog accepted duplicate IDs")
} catch PanelStickerIndexBuilderError.invalidIndex {}
var migration = try PanelStickerIndexReembedding(index: oldIndex, dimension: 2, revision: 1)
do {
    try migration.advance(maximum: 10, modelDimension: { 2 }, modelRevision: { 1 }, embed: { _, _ in nil })
    fatalError("unavailable embedding assets were accepted")
} catch PanelStickerReembeddingError.modelNotReady {}
check(migration.completed == 0 && parse(metadata: original.metadata, vectors: original.vectors)!.records[0].timestamp == 234, "failed migration altered the original")
try migration.advance(maximum: 10, modelDimension: { 2 }, modelRevision: { 1 }, embed: { _, _ in [0, 1] })
let migrated = try migration.snapshot()
var migratedIndex: DocumentStickerIndex?
try migrated.forEach { bytes in migratedIndex = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!) }
let migratedValue = migratedIndex!
check(migratedValue.dimension == 2 && migratedValue.rowCount == 2, "migration did not reembed both captions")
check(migratedValue.records[0].hasText == true && migratedValue.records[0].timestamp == 234 && migratedValue.records[0].tags == ["cat"], "migration lost metadata")
check(migratedValue.records[0].primaryLanguage == "ru", "migration lost the source language")
let legacyMetadata = Data("""
{"version":1,"dimension":0,"modelRevision":0,"rowCount":0,"freeRows":[],"records":[{"fileId":{"namespace":5,"id":17},"captionPrimary":"кот","captionEnglish":"cat","tags":["cat"],"revision":1,"primaryRow":-1,"englishRow":-1}]}
""".utf8)
let legacyIndex = parse(metadata: legacyMetadata, vectors: Data())!
var legacyMigration = try PanelStickerIndexReembedding(index: legacyIndex, dimension: 2, revision: 1)
try legacyMigration.advance(maximum: 10, modelDimension: { 2 }, modelRevision: { 1 }, embed: { _, _ in [0, 1] })
let legacyResult = try legacyMigration.snapshot()
var legacyAfterValue: DocumentStickerIndex?
try legacyResult.forEach { bytes in legacyAfterValue = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!) }
let legacyAfter = legacyAfterValue!
check(legacyAfter.records[0].hasText == nil && legacyAfter.records[0].timestamp == nil && legacyAfter.records[0].primaryLanguage == nil, "unknown legacy metadata was invented")
var multiBuilder = try PanelStickerIndexBuilder(dimension: 0, modelRevision: 0, existing: nil)
let wideDescription = StickerDescription(captionPrimary: "кот", captionEnglish: "cat", tags: [String(repeating: "中", count: 8192)], hasText: false)
for value in 0..<60 {
    try multiBuilder.upsert(id: StickerRankFileId(namespace: 8, id: Int64(value)), description: wideDescription, timestamp: Int32(value), primary: nil, english: nil)
}
let multi = try multiBuilder.snapshot()
let multiIndex = parse(metadata: multi.metadata, vectors: multi.vectors)!
var multiMigration = try PanelStickerIndexReembedding(index: multiIndex, dimension: 2, revision: 1)
while !multiMigration.isComplete {
    try multiMigration.advance(maximum: 10, modelDimension: { 2 }, modelRevision: { 1 }, embed: { _, _ in [0, 1] })
}
let pages = try multiMigration.snapshot()
var pageCount = 0
var recordCount = 0
try pages.forEach { bytes in
    let page = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!
    pageCount += 1
    recordCount += page.records.count
}
check(pageCount > 1 && recordCount == 60, "reembedding did not stream all records across pages")
var originalPages: [DocumentStickerIndex] = []
try PanelStickerPagePartition.forEachPage(multiIndex) { bytes in
    originalPages.append(DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!)
}
check(originalPages.count > 1, "multi-page input did not split")
var lazyMigration = try PanelStickerIndexReembedding(indexes: originalPages.map(PanelStickerPageHeader.init), dimension: 2, revision: 1)
do {
    try lazyMigration.load(originalPages[1], at: 0)
    fatalError("migration accepted the wrong source page")
} catch PanelStickerReembeddingError.incompleteMetadata {}
while !lazyMigration.isComplete {
    if let position = lazyMigration.needsPage { try lazyMigration.load(originalPages[position], at: position) }
    try lazyMigration.advance(maximum: 10, modelDimension: { 2 }, modelRevision: { 1 }, embed: { _, _ in [0, 1] })
}
let lazyPages = try lazyMigration.snapshot()
var lazyCount = 0
try lazyPages.forEach { bytes in
    lazyCount += DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!.records.count
}
check(lazyCount == 60, "page-by-page reembedding lost records")
print("sticker index builder checks passed")
