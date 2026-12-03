import Foundation

public struct DocumentRegexFilterList: Codable {
    public static let maximumBytes = 256 * 1024
    public static let maximumPatterns = 128
    public static let maximumPatternLength = 512

    public let patterns: [String]

    public init(patterns: [String]) {
        self.patterns = patterns
    }

    fileprivate var isValid: Bool {
        return patterns.count <= Self.maximumPatterns && Set(patterns).count == patterns.count
            && patterns.allSatisfy { !$0.isEmpty && !$0.hasPrefix("#") && $0.utf16.count <= Self.maximumPatternLength }
    }
}

public extension DocumentClient {
    @discardableResult
    func parseRegexFilterList(_ data: Data, completion: @escaping (DocumentRegexFilterList?) -> Void) -> DocumentCancellation {
        return parseNativeValue(data: data, kind: .regexFilterList, decode: { data in
            guard let result = DocumentWire.decode(DocumentRegexFilterList.self, data: data), result.isValid else { return nil }
            return result
        }, completion: completion)
    }
}
