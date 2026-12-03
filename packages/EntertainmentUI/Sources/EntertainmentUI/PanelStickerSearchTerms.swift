import DocumentXPC
import StickerSemanticIndex

enum PanelStickerSearchTerms {
    struct Selection {
        let row: Int32
        let terms: [String]
    }

    static func select(record: DocumentStickerIndex.Record, script: StickerScript, usePrimary: Bool, relation: PanelStickerLanguagePolicy.Relation) -> Selection {
        let primary = usePrimary && !record.captionPrimary.isEmpty && relation != .different
        let row = primary ? record.primaryRow : (script == .latin ? record.englishRow : -1)
        let caption = primary ? record.captionPrimary : (script == .latin ? record.captionEnglish : "")
        return Selection(row: row, terms: StickerTextTokenizer.searchTerms(caption: caption, tags: record.tags))
    }
}
