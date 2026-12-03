import Foundation
import DocumentXPC

enum DocumentSocialMediaParser {
    private typealias Manifest = DocumentSocialMediaManifest
    private typealias Asset = DocumentSocialMediaManifest.Asset
    private typealias Object = [String: Any]

    static func manifest(_ input: DocumentSocialMediaRequest) -> DocumentSocialMediaManifest {
        let result: Manifest?
        switch input.source {
        case .instagramEmbed:
            result = String(data: input.body, encoding: .utf8).flatMap { instagramEmbed($0, source: input.source) }
        case .instagramPage:
            result = String(data: input.body, encoding: .utf8).flatMap { instagramPage($0, input: input) }
        case .tiktokPage:
            result = String(data: input.body, encoding: .utf8).flatMap { tiktokPage($0, input: input) }
        case .tiktokFallback:
            result = tiktokFallback(input)
        case .youtubePage:
            result = String(data: input.body, encoding: .utf8).flatMap { youtubePage($0, input: input) }
        }
        guard let result, result.isValid(for: input.source) else { return Manifest(outcome: .unavailable) }
        return result
    }

    private static func instagramEmbed(_ html: String, source: DocumentSocialMediaSource) -> Manifest? {
        let pattern = #""video_url"\s*:\s*("(?:\\.|[^"\\])*")"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var text = html
        for _ in 0..<3 {
            var asset: Asset?
            regex.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
                guard let match, match.range(at: 1).length <= DocumentSocialMediaRequest.maximumURLBytes * 2,
                      let range = Range(match.range(at: 1), in: text),
                      let values = try? JSONDecoder().decode([String].self, from: Data(("[" + text[range] + "]").utf8)),
                      let value = values.first,
                      let file = mediaAsset([value], source: source) else { return }
                asset = file
                stop.pointee = true
            }
            if let asset { return Manifest(outcome: .video, assets: [asset]) }
            text = text.replacingOccurrences(of: "\\\\", with: "\\").replacingOccurrences(of: "\\\"", with: "\"")
        }
        return nil
    }

    private static func instagramPage(_ html: String, input: DocumentSocialMediaRequest) -> Manifest? {
        var scan = html.startIndex
        for _ in 0..<512 {
            guard let open = html.range(of: "<script", options: .caseInsensitive, range: scan..<html.endIndex),
                  let bodyStart = html[open.upperBound...].firstIndex(of: ">"),
                  let close = html.range(of: "</script>", options: .caseInsensitive, range: html.index(after: bodyStart)..<html.endIndex) else { return nil }
            scan = close.upperBound
            guard html[open.upperBound..<bodyStart].range(of: "data-sjs", options: .caseInsensitive) != nil,
                  let root = try? JSONSerialization.jsonObject(with: Data(html[html.index(after: bodyStart)..<close.lowerBound].utf8)) else { continue }
            if let asset = instagramAsset(root, input: input) { return Manifest(outcome: .video, assets: [asset]) }
        }
        return nil
    }

    private static func instagramAsset(_ root: Any, input: DocumentSocialMediaRequest) -> Asset? {
        var pending: [(Any, Int)] = [(root, 0)]
        for _ in 0..<60_000 {
            guard let (node, depth) = pending.popLast() else { break }
            if let object = node as? Object {
                if object["code"] as? String == input.identifier,
                   let available = object["if_not_gated_logged_out"] as? Object,
                   let versions = available["video_versions"] as? [Object],
                   let asset = mediaAsset(versions.prefix(32).compactMap { $0["url"] as? String }, source: input.source) {
                    return asset
                }
                if depth < 32 {
                    pending.append(contentsOf: object.values.prefix(512).map { ($0, depth + 1) })
                }
            } else if depth < 32, let list = node as? [Any] {
                pending.append(contentsOf: list.prefix(512).map { ($0, depth + 1) })
            }
        }
        return nil
    }

    private static func tiktokPage(_ html: String, input: DocumentSocialMediaRequest) -> Manifest? {
        let marker = html.range(of: #""__UNIVERSAL_DATA_FOR_REHYDRATION__""#)
        if marker == nil, html.contains("Please wait...") || html.contains(#"id="cs""#) {
            return Manifest(outcome: .restricted)
        }
        if let heading = html.range(of: "<title>", options: .caseInsensitive),
           let end = html.range(of: "</title>", options: .caseInsensitive, range: heading.upperBound..<html.endIndex) {
            let title = html[heading.upperBound..<end.lowerBound].prefix(256).lowercased()
            if title.contains("access denied") || title.contains("verify") || title.contains("security check") {
                return Manifest(outcome: .restricted)
            }
        }
        guard let marker,
              let start = html[marker.upperBound...].firstIndex(of: ">"),
              let end = html.range(of: "</script>", options: .caseInsensitive, range: html.index(after: start)..<html.endIndex),
              let root = object(Data(html[html.index(after: start)..<end.lowerBound].utf8)),
              let scope = root["__DEFAULT_SCOPE__"] as? Object,
              let detail = scope["webapp.video-detail"] as? Object else { return nil }
        let status = integer(detail["statusCode"]) ?? 0
        if status == 10216 || status == 10222 { return Manifest(outcome: .restricted) }
        guard status == 0, let info = detail["itemInfo"] as? Object, let item = info["itemStruct"] as? Object else { return nil }
        if !input.identifier.isEmpty, let id = item["id"] as? String, id != input.identifier { return nil }
        if item["isContentClassified"] as? Bool == true { return Manifest(outcome: .restricted) }
        if let imagePost = item["imagePost"] as? Object, let images = imagePost["images"] as? [Object], !images.isEmpty {
            let wanted = images.prefix(DocumentSocialMediaRequest.maximumAssets)
            let assets = wanted.compactMap { image -> Asset? in
                mediaAsset(urlStrings((image["imageURL"] as? Object)?["urlList"]), source: input.source)
            }
            return assets.count == wanted.count ? Manifest(outcome: .photos, assets: assets) : nil
        }
        guard let video = item["video"] as? Object else { return nil }
        var best: (bitrate: Int64, urls: [String])?
        if let variants = video["bitrateInfo"] as? [Object] {
            for variant in variants.prefix(100) {
                guard let codec = variant["CodecType"] as? String, codec.lowercased().hasPrefix("h264"),
                      let play = variant["PlayAddr"] as? Object else { continue }
                let urls = urlStrings(play["UrlList"])
                let bitrate = integer(variant["Bitrate"]) ?? 0
                if !urls.isEmpty, best.map({ bitrate > $0.bitrate }) ?? true {
                    best = (bitrate, urls)
                }
            }
        }
        let direct = (best?.urls ?? []) + urlStrings(video["playAddr"])
        let downloads = urlStrings(video["downloadAddr"]) + urlStrings((video["download"] as? Object)?["url"])
        guard let asset = mediaAsset(direct + downloads, source: input.source) else { return nil }
        return Manifest(outcome: .video, assets: [asset])
    }

    private static func tiktokFallback(_ input: DocumentSocialMediaRequest) -> Manifest? {
        guard let root = object(input.body), integer(root["code"]) == 0, let item = root["data"] as? Object else { return nil }
        if !input.identifier.isEmpty,
           let id = item["id"] as? String ?? item["aweme_id"] as? String, id != input.identifier { return nil }
        let base = URL(string: "https://www.tikwm.com/")
        if let images = item["images"] as? [String], !images.isEmpty {
            let wanted = images.prefix(DocumentSocialMediaRequest.maximumAssets)
            let assets = wanted.compactMap { mediaAsset([$0], source: input.source, base: base) }
            return assets.count == wanted.count ? Manifest(outcome: .photos, assets: assets) : nil
        }
        guard let asset = mediaAsset([item["hdplay"], item["play"]].compactMap { $0 as? String }, source: input.source, base: base) else { return nil }
        return Manifest(outcome: .video, assets: [asset])
    }

    private static func youtubePage(_ html: String, input: DocumentSocialMediaRequest) -> Manifest? {
        guard let marker = html.range(of: "ytInitialPlayerResponse"),
              let equals = html[marker.upperBound...].prefix(25).firstIndex(of: "="),
              let jsonStart = html[html.index(after: equals)...].prefix(25).firstIndex(of: "{"),
              let data = balancedObject(in: html, start: jsonStart),
              let root = object(data) else { return nil }
        let status = (root["playabilityStatus"] as? Object)?["status"] as? String
        if status == "LOGIN_REQUIRED" || status == "AGE_CHECK_REQUIRED" || status == "CONTENT_CHECK_REQUIRED" {
            return Manifest(outcome: .restricted)
        }
        guard status == "OK", let details = root["videoDetails"] as? Object,
              details["videoId"] as? String == input.identifier,
              let seconds = integer(details["lengthSeconds"]), (1...180).contains(seconds),
              let data = root["streamingData"] as? Object else { return nil }

        let progressive = pickVideo((data["formats"] as? [Object]) ?? [], source: input.source)
        let adaptive = (data["adaptiveFormats"] as? [Object]) ?? []
        if let video = pickVideo(adaptive, source: input.source),
           let audio = pickAudio(adaptive, source: input.source) {
            return Manifest(outcome: .adaptiveVideo, assets: [video, audio] + [progressive].compactMap { $0 }, duration: Double(seconds))
        }
        if let progressive {
            return Manifest(outcome: .video, assets: [progressive], duration: Double(seconds))
        }
        return nil
    }

    private static func pickVideo(_ formats: [Object], source: DocumentSocialMediaSource) -> Asset? {
        var best: (area: Int64, bitrate: Int64, asset: Asset)?
        for format in formats.prefix(200) {
            guard let type = format["mimeType"] as? String, type.hasPrefix("video/mp4"), type.contains("avc1"),
                  let width = integer(format["width"]), let height = integer(format["height"]),
                  (1...1080).contains(min(width, height)), max(width, height) <= 16384,
                  let value = format["url"] as? String,
                  let asset = mediaAsset([value], source: source, size: integer(format["contentLength"])) else { continue }
            let quality = (width * height, integer(format["bitrate"]) ?? 0)
            if best.map({ quality > ($0.area, $0.bitrate) }) ?? true {
                best = (quality.0, quality.1, asset)
            }
        }
        return best?.asset
    }

    private static func pickAudio(_ formats: [Object], source: DocumentSocialMediaSource) -> Asset? {
        var best: (original: Int, bitrate: Int64, asset: Asset)?
        for format in formats.prefix(200) {
            let track = format["audioTrack"] as? Object
            guard let type = format["mimeType"] as? String, type.hasPrefix("audio/mp4"), type.contains("mp4a"),
                  format["isDrc"] as? Bool != true, track?["isAutoDubbed"] as? Bool != true,
                  let value = format["url"] as? String,
                  let asset = mediaAsset([value], source: source, size: integer(format["contentLength"])) else { continue }
            let quality = (track?["audioIsDefault"] as? Bool == true ? 1 : 0, integer(format["bitrate"]) ?? 0)
            if best.map({ quality > ($0.original, $0.bitrate) }) ?? true {
                best = (quality.0, quality.1, asset)
            }
        }
        return best?.asset
    }

    private static func balancedObject(in text: String, start: String.Index) -> Data? {
        var depth = 0
        var quoted = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let char = text[index]
            if escaped {
                escaped = false
            } else if quoted {
                if char == "\\" { escaped = true }
                if char == "\"" { quoted = false }
            } else if char == "\"" {
                quoted = true
            } else if char == "{" {
                depth += 1
                if depth > 64 { return nil }
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return Data(text[start...index].utf8) }
            }
            text.formIndex(after: &index)
        }
        return nil
    }

    private static func mediaAsset(_ values: [String], source: DocumentSocialMediaSource, base: URL? = nil, size: Int64? = nil) -> Asset? {
        guard size.map({ (1...DocumentSocialMediaRequest.maximumFileBytes).contains($0) }) ?? true else { return nil }
        var seen = Set<URL>()
        let urls = values.prefix(128).compactMap { value -> URL? in
            guard !value.isEmpty, value.utf8.count <= DocumentSocialMediaRequest.maximumURLBytes,
                  let url = URL(string: value.hasPrefix("//") ? "https:" + value : value, relativeTo: base)?.absoluteURL,
                  source.permitsMedia(url), seen.insert(url).inserted else { return nil }
            return url
        }
        guard let first = urls.first else { return nil }
        return Asset(url: first, alternatives: Array(urls.dropFirst().prefix(DocumentSocialMediaRequest.maximumAlternatives)), expectedSize: size)
    }

    private static func urlStrings(_ value: Any?) -> [String] {
        if let value = value as? String { return [value] }
        return ((value as? [Any]) ?? []).prefix(128).compactMap { ($0 as? String) ?? (($0 as? Object)?["src"] as? String) }
    }

    private static func object(_ data: Data) -> Object? {
        return (try? JSONSerialization.jsonObject(with: data)) as? Object
    }

    private static func integer(_ value: Any?) -> Int64? {
        if let text = value as? String { return Int64(text) }
        guard let number = value as? NSNumber else { return nil }
        return Int64(exactly: number.doubleValue)
    }
}
