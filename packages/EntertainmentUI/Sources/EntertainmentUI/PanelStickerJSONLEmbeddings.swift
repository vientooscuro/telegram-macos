import StickerSemanticIndex

struct PanelStickerJSONLEmbeddings {
    let primary: [Float]?
    let english: [Float]

    static func make(primary: String, english: String, tags: [String], embed: (String, StickerScript) -> [Float]?) -> PanelStickerJSONLEmbeddings? {
        let tagText = tags.joined(separator: " ")
        let primaryVector: [Float]?
        if let script = StickerScript.detect(in: primary) {
            guard let vector = embed(primary + " " + tagText, script) else { return nil }
            primaryVector = vector
        } else {
            primaryVector = nil
        }
        guard let englishVector = embed(english + " " + tagText, .latin) else { return nil }
        return PanelStickerJSONLEmbeddings(primary: primaryVector, english: englishVector)
    }
}
