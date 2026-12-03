import Foundation

enum PanelStickerRankSafety {
    static func vector(_ input: [Float]?) -> [Float]? {
        guard let input else { return nil }
        var squaredNorm = 0.0
        for value in input {
            guard value.isFinite else { return nil }
            squaredNorm += Double(value) * Double(value)
            guard squaredNorm.isFinite, squaredNorm <= Double(Float.greatestFiniteMagnitude) / 2 else { return nil }
        }
        return input
    }
}
