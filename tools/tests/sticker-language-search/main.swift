import Foundation

let json = Data("""
{"fileId":{"namespace":1,"id":42},"captionPrimary":"кот","captionEnglish":"a feline","tags":["котёнок","kitten"],"primaryLanguage":"ru","revision":1,"primaryRow":0,"englishRow":1}
""".utf8)
let record = try JSONDecoder().decode(DocumentStickerIndex.Record.self, from: json)
let relation = PanelStickerLanguagePolicy.relation(stored: record.primaryLanguage, current: "en")
let selected = PanelStickerSearchTerms.select(record: record, script: .latin, usePrimary: true, relation: relation)
precondition(selected.row == 1, "different language used the primary vector")
let candidate = StickerRankCandidate(fileId: StickerRankFileId(namespace: 1, id: 42), vector: nil, tags: selected.terms)
precondition(StickerRanker.rank(queryVector: nil, queryTokens: ["kitten"], candidates: [candidate], threshold: 0.35, limit: 10).count == 1, "English tag disappeared after changing language")
let matching = PanelStickerSearchTerms.select(record: record, script: .cyrillic, usePrimary: true, relation: .matching)
precondition(matching.row == 0 && matching.terms.contains("котёнок"), "matching language lost primary terms")
let foreign = PanelStickerSearchTerms.select(record: record, script: .cyrillic, usePrimary: true, relation: .different)
precondition(foreign.row == -1 && foreign.terms.contains("котёнок"), "different language discarded a stored tag")
print("sticker language search checks passed")
