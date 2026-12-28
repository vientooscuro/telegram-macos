import Foundation

public enum LinkPreviewMirrors {
    private static let hosts: [String: String] = [
        "x.com": "fixupx.com", "www.x.com": "fixupx.com",
        "twitter.com": "fxtwitter.com", "www.twitter.com": "fxtwitter.com",
        "instagram.com": "ddinstagram.com", "www.instagram.com": "ddinstagram.com",
        "vm.tiktok.com": "vm.vxtiktok.com", "www.reddit.com": "www.vxreddit.com",
        "bsky.app": "fxbsky.app", "www.pixiv.net": "www.phixiv.net"
    ]

    public static func requests(_ originals: [String], enabled: Bool, secretChat: Bool) -> [String] {
        guard enabled, !secretChat else { return originals }
        let candidates = originals.map(mirror)
        return Set(candidates).count == candidates.count ? candidates : originals
    }

    private static func mirror(_ url: String) -> String {
        let qualified = url.range(of: "://") == nil ? "https://" + url : url
        guard var components = URLComponents(string: qualified),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              components.user == nil, components.password == nil, components.port == nil,
              let host = components.host?.lowercased(), let mirror = hosts[host] else { return url }
        components.scheme = "https"
        components.host = mirror
        components.query = nil
        components.fragment = nil
        return components.string ?? url
    }
}
