import Foundation

enum PanelStickerLanguagePolicy {
    enum Relation {
        case matching
        case different
        case unknown
    }

    static func relation(stored: String?, current: String) -> Relation {
        guard let stored, !stored.isEmpty else { return .unknown }
        let source = stored.replacingOccurrences(of: "_", with: "-").lowercased()
        let target = current.replacingOccurrences(of: "_", with: "-").lowercased()
        return source == target ? .matching : .different
    }
}
