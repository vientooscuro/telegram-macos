import Foundation

public struct PreparedMessageLink: Equatable {
    public let url: String?
    public let text: String?
    public let recipient: String?

    public init(url: String?, text: String?, recipient: String? = nil) {
        self.url = url
        self.text = text
        self.recipient = recipient
    }

    public init?(_ source: String) {
        guard let components = Self.components(source), let host = components.host?.lowercased(),
              components.user == nil, components.password == nil else { return nil }
        let parameters = components.queryItems ?? []
        func value(_ name: String) -> String? {
            return parameters.last(where: { $0.name == name && $0.value != nil })?.value
        }
        let text = value("text")
        let path = components.path
        switch components.scheme?.lowercased() {
        case "tg", "telegram":
            guard path.isEmpty || path == "/" else { return nil }
            if host == "msg" {
                let recipient = value("to")
                let url = value("url")
                guard recipient != nil || text != nil || url != nil else { return nil }
                self.init(url: url, text: text?.replacingOccurrences(of: "+", with: " "), recipient: recipient)
            } else {
                guard host == "msg_url", let url = value("url") else { return nil }
                self.init(url: url, text: text)
            }
        case "http", "https":
            guard isTelegramLinkHost(host),
                  ["/share", "/share/", "/share/url", "/share/url/"].contains(path),
                  let url = value("url") else { return nil }
            self.init(url: url, text: text)
        default:
            return nil
        }
    }

    private static func components(_ source: String) -> URLComponents? {
        if let components = URLComponents(string: source), components.scheme != nil {
            return components
        }
        return URLComponents(string: "https://" + source)
    }
}

public func isTelegramLinkHost(_ host: String) -> Bool {
    let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return ["t.me", "telegram.me", "telegram.dog"].contains { domain in
        return normalized == domain || normalized.hasSuffix("." + domain)
    }
}
