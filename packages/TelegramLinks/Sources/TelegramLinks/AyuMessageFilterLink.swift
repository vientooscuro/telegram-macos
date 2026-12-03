import Foundation

public enum AyuMessageFilterLink: Equatable {
    case settings
    case importList(URL)
    case unsupported

    private static let allowedHosts: Set<String> = [
        "dpaste.com", "gist.githubusercontent.com", "pastebin.com", "nekobin.com"
    ]

    public init?(_ link: String) {
        guard let components = URLComponents(string: link), components.scheme?.lowercased() == "tg",
              components.host?.lowercased() == "ayu" else { return nil }
        guard components.port == nil, components.user == nil, components.password == nil else {
            self = .unsupported
            return
        }
        let path = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.removingPercentEncoding?.lowercased() == "filters" {
            self = .settings
            return
        }
        let parts = path.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].removingPercentEncoding?.lowercased() == "filters",
              parts[1].removingPercentEncoding?.lowercased() == "import", !parts[3].isEmpty,
              Self.allowedHosts.contains(parts[2].lowercased()),
              let url = URL(string: "https://\(parts[2])/\(parts[3])"), Self.allowsImportURL(url) else {
            self = .unsupported
            return
        }
        self = .importList(url)
    }

    public static func allowsImportURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return allowedHosts.contains(host)
    }
}
