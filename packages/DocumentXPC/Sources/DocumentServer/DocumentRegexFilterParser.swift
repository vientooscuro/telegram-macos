import DocumentXPC
import Foundation

enum DocumentRegexFilterParser {
    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentRegexFilterList.maximumBytes,
              let text = String(data: data, encoding: .utf8) else { return nil }
        var seen = Set<String>()
        var patterns: [String] = []
        var hasPatternLine = false
        for line in text.split(whereSeparator: \.isNewline) {
            let pattern = line.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty, !pattern.hasPrefix("#") else { continue }
            hasPatternLine = true
            guard pattern.utf16.count <= DocumentRegexFilterList.maximumPatternLength, seen.insert(pattern).inserted else { continue }
            patterns.append(pattern)
        }
        guard hasPatternLine else { return nil }
        return DocumentWire.encode(DocumentRegexFilterList(patterns: Array(patterns.suffix(DocumentRegexFilterList.maximumPatterns))))
    }
}
