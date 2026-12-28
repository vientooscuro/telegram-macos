import Foundation
import PlatformServices
import SwiftSignalKit

public struct LocalMessageFilterPreferences: Equatable {
    public var hidesServiceMessages: Bool
    public var filtersIncomingMessages: Bool
    public var ignoresCase: Bool
    public var patterns: [String]

    private static let key = "ForkLocalMessageFilters.v1"
    private static let value = ValuePromise(current, ignoreRepeated: true)

    public static var current: Self {
        let settings = UserDefaults.settings.dictionary(forKey: key)
        return Self(
            hidesServiceMessages: settings?["hidesServiceMessages"] as? Bool ?? false,
            filtersIncomingMessages: settings?["filtersIncomingMessages"] as? Bool ?? false,
            ignoresCase: settings?["ignoresCase"] as? Bool ?? true,
            patterns: Array((settings?["patterns"] as? [String] ?? []).suffix(64))
        )
    }

    public static var changed: Signal<Self, NoError> {
        return value.get()
    }

    public mutating func replacePatterns(with text: String) -> Bool {
        let options: NSRegularExpression.Options = ignoresCase ? [.caseInsensitive] : []
        var updated: [String] = []
        let existing = Set(patterns)
        for line in text.split(whereSeparator: \.isNewline) {
            let pattern = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else { continue }
            guard updated.count < 64, pattern.utf16.count <= 512,
                  existing.contains(pattern) || (try? NSRegularExpression(pattern: pattern, options: options)) != nil else { return false }
            updated.append(pattern)
        }
        patterns = updated
        return true
    }

    public mutating func appendPatterns(_ incoming: [String]) {
        var existing = Set(patterns)
        for pattern in incoming where pattern.utf16.count <= 512 && existing.insert(pattern).inserted {
            patterns.append(pattern)
        }
        if patterns.count > 64 {
            patterns = Array(patterns.suffix(64))
        }
        filtersIncomingMessages = true
    }

    public static func literalPattern(for text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.prefix(513).count <= 512 else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: trimmed)
        var pattern = ""
        for scalar in escaped.unicodeScalars {
            if CharacterSet.newlines.contains(scalar) {
                pattern += "\\x{\(String(scalar.value, radix: 16))}"
            } else {
                pattern.unicodeScalars.append(scalar)
            }
        }
        return pattern.utf16.count <= 512 ? pattern : nil
    }

    public func save() {
        UserDefaults.settings.set([
            "hidesServiceMessages": hidesServiceMessages,
            "filtersIncomingMessages": filtersIncomingMessages,
            "ignoresCase": ignoresCase,
            "patterns": patterns
        ], forKey: Self.key)
        Self.value.set(self)
    }
}
