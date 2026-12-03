import Foundation
import DocumentXPC

enum DocumentForkReleaseParser {
    private struct Release: Decodable {
        let tag_name: String
        let name: String?
        let html_url: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
    }

    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentForkReleaseWire.maximumInputBytes,
              let releases = try? JSONDecoder().decode([Release].self, from: data), releases.count <= 100 else { return nil }
        var result: [DocumentForkRelease] = []
        let eligible = releases.filter { !$0.draft }
        for release in eligible {
            guard let build = release.tag_name.split(separator: "-").reversed().compactMap({ Int($0) }).first,
                  build >= 0, build <= Int(UInt32.max),
                  let url = URL(string: release.html_url), url.scheme == "https", url.host?.lowercased() == "github.com",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.path == "/vientooscuro/telegram-macos/releases/tag/" + release.tag_name,
                  url.query == nil, url.fragment == nil else { continue }
            let title = String((release.name ?? release.tag_name).prefix(120))
            let notes = String((release.body ?? "").prefix(1000))
            let candidate = DocumentForkRelease(tag: release.tag_name, title: title, notes: notes, build: build, prerelease: release.prerelease)
            guard DocumentForkReleaseWire.encode(.init(releases: [candidate], hadEligibleReleases: true)) != nil else { continue }
            result.append(candidate)
        }
        return DocumentForkReleaseWire.encode(.init(releases: result, hadEligibleReleases: !eligible.isEmpty))
    }
}
