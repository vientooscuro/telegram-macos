import StickerSemanticIndex

enum PanelStickerRankMerge {
    static func append(_ incoming: [StickerRankResult], to results: inout [StickerRankResult], limit: Int) {
        results.append(contentsOf: incoming)
        results.sort { $0.score == $1.score ? $0.fileId.id < $1.fileId.id : $0.score > $1.score }
        if results.count > limit { results.removeSubrange(limit..<results.count) }
    }
}
