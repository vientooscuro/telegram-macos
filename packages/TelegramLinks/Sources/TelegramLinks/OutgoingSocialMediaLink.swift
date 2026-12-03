import Foundation

public enum OutgoingSocialMediaLink: Equatable {
    case tiktok(URL)
    case youtubeShort(videoID: String, url: URL)
    case instagramVideo(shortcode: String, url: URL)

    public var sourceURL: URL {
        switch self {
        case let .tiktok(url), let .youtubeShort(_, url), let .instagramVideo(_, url):
            return url
        }
    }

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 8192,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let value = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = components.host?.lowercased(),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443 else { return nil }
        components.scheme = "https"
        components.host = host
        components.port = nil
        components.fragment = nil
        guard let url = components.url else { return nil }
        let path = components.path.split(separator: "/").map(String.init)
        if host == "tiktok.com" || host.hasSuffix(".tiktok.com") {
            let post = path.count >= 3 && path[0].hasPrefix("@") &&
                (path[1] == "video" || path[1] == "photo") && Self.isItemID(path[2])
            let legacy = path.count == 2 && path[0] == "v" &&
                path[1].hasSuffix(".html") && Self.isItemID(String(path[1].dropLast(5)))
            let short = ((host == "vm.tiktok.com" || host == "vt.tiktok.com") && path.count == 1 && Self.isTikTokShortCode(path[0])) ||
                (path.count == 2 && path[0] == "t" && Self.isTikTokShortCode(path[1]))
            guard post || legacy || short else { return nil }
            self = .tiktok(url)
        } else if ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) {
            guard path.count == 2, path[0] == "shorts", path[1].utf8.count == 11, Self.isCode(path[1]) else { return nil }
            self = .youtubeShort(videoID: path[1], url: url)
        } else if ["instagram.com", "www.instagram.com", "m.instagram.com"].contains(host) {
            let index = path.count == 2 ? 0 : (path.count == 3 && path[0] != "share" ? 1 : -1)
            guard index >= 0, ["reel", "reels", "p"].contains(path[index]), Self.isCode(path[index + 1]),
                  path[index + 1] != "audio", path[index + 1].utf8.count <= 28,
                  let canonical = URL(string: "https://www.instagram.com/reel/" + path[index + 1] + "/") else { return nil }
            self = .instagramVideo(shortcode: path[index + 1], url: canonical)
        } else {
            return nil
        }
    }

    private static func isItemID(_ value: String) -> Bool {
        return (10...25).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isTikTokShortCode(_ value: String) -> Bool {
        return !value.isEmpty && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
        }
    }

    private static func isCode(_ value: String) -> Bool {
        return (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
