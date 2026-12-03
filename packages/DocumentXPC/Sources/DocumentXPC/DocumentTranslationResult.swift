import Foundation

public struct DocumentTranslationResult: Codable {
    public static let maximumInputBytes = 256 * 1024
    public static let maximumTexts = 50
    public let texts: [String]

    public init(texts: [String]) {
        self.texts = texts
    }

    public var isValid: Bool {
        !texts.isEmpty && texts.count <= Self.maximumTexts &&
            texts.allSatisfy { $0.utf8.count <= 65536 } &&
            texts.reduce(0) { $0 + $1.utf8.count } <= Self.maximumInputBytes
    }
}
