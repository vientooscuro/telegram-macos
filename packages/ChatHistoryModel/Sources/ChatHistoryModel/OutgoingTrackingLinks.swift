import Foundation

enum OutgoingTrackingLinks {
    struct Result {
        let text: String
        let hiddenLinks: [Range<Int>: String]
        fileprivate let removedRanges: [Range<Int>]

        func project(_ range: Range<Int>) -> Range<Int> {
            func projectOffset(_ offset: Int) -> Int {
                let removedLength = removedRanges.lazy.prefix { $0.lowerBound < offset }.reduce(0) { length, removed in
                    length + min(offset, removed.upperBound) - removed.lowerBound
                }
                return offset - removedLength
            }
            return projectOffset(range.lowerBound) ..< projectOffset(range.upperBound)
        }
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let trackingNames: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "ysclid",
        "igshid", "mc_cid", "mc_eid", "srsltid"
    ]
    private static let signedNames: Set<String> = [
        "signature", "sig", "hmac", "hash", "token", "access_token", "auth", "authorization",
        "awsaccesskeyid", "key-pair-id", "policy", "expires", "exp", "x-signature", "mac"
    ]

    static func clean(_ text: String, codeRanges: [Range<Int>] = [], hiddenLinks: [Range<Int>: String] = [:]) -> Result? {
        var cleanedHiddenLinks: [Range<Int>: String] = [:]
        for (range, url) in hiddenLinks where !codeRanges.contains(where: { $0.overlaps(range) }) {
            let removed = trackingRanges(in: url)
            if !removed.isEmpty {
                cleanedHiddenLinks[range] = removing(removed, from: url)
            }
        }

        var removedRanges: [Range<Int>] = []
        if text.contains("?"), let detector {
            let source = text as NSString
            detector.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, _ in
                guard let match, let scheme = match.url?.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
                    return
                }
                let link = match.range.location ..< NSMaxRange(match.range)
                guard !codeRanges.contains(where: { $0.overlaps(link) }),
                      !hiddenLinks.keys.contains(where: { $0.overlaps(link) }) else {
                    return
                }
                let url = source.substring(with: match.range)
                removedRanges.append(contentsOf: trackingRanges(in: url).map { range in
                    (range.lowerBound + link.lowerBound) ..< (range.upperBound + link.lowerBound)
                })
            }
        }
        guard !removedRanges.isEmpty || !cleanedHiddenLinks.isEmpty else { return nil }
        return Result(text: removing(removedRanges, from: text), hiddenLinks: cleanedHiddenLinks, removedRanges: removedRanges)
    }

    private static func removing(_ ranges: [Range<Int>], from text: String) -> String {
        let result = NSMutableString(string: text)
        for range in ranges.reversed() {
            result.deleteCharacters(in: NSRange(range))
        }
        return result as String
    }

    private static func trackingRanges(in source: String) -> [Range<Int>] {
        let fragment = source.firstIndex(of: "#") ?? source.endIndex
        guard let question = source[..<fragment].firstIndex(of: "?"),
              !source.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return []
        }

        let parsed = URLComponents(string: source)
        let components = parsed?.scheme == nil ? URLComponents(string: "https://" + source) : parsed
        guard let components, let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", components.url != nil,
              components.user == nil, components.password == nil,
              var host = components.host?.lowercased(), !host.isEmpty else {
            return []
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }

        let queryStart = source.index(after: question)
        let pairs = source[queryStart ..< fragment].split(separator: "&", omittingEmptySubsequences: false)
        let shareHost = ["youtube.com", "youtu.be", "spotify.com"].contains { host == $0 || host.hasSuffix("." + $0) }
        var kept: [Substring] = []
        var didRemoveTracking = false
        for pair in pairs {
            let encodedKey = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? pair
            guard let key = String(encodedKey).removingPercentEncoding?.lowercased(),
                  !signedNames.contains(key), !key.hasPrefix("x-amz-"), !key.hasPrefix("x-goog-") else {
                return []
            }
            if key.hasPrefix("utm_") || trackingNames.contains(key) || (key == "si" && shareHost) {
                didRemoveTracking = true
            } else if !pair.isEmpty {
                kept.append(pair)
            }
        }
        guard didRemoveTracking else { return [] }
        guard !kept.isEmpty else { return [NSRange(question ..< fragment, in: source).integerRange] }

        var removed: [Range<Int>] = []
        var cursor = queryStart
        for (index, pair) in kept.enumerated() {
            let start = index == 0 ? pair.startIndex : source.index(before: pair.startIndex)
            if cursor < start {
                removed.append(NSRange(cursor ..< start, in: source).integerRange)
            }
            cursor = pair.endIndex
        }
        if cursor < fragment {
            removed.append(NSRange(cursor ..< fragment, in: source).integerRange)
        }
        return removed
    }
}

private extension NSRange {
    var integerRange: Range<Int> { location ..< NSMaxRange(self) }
}
