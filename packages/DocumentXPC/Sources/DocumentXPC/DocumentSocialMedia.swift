import Foundation

public enum DocumentSocialMediaSource: UInt8, Codable, CaseIterable {
    case instagramEmbed = 1
    case instagramPage
    case tiktokPage
    case tiktokFallback
    case youtubePage

    public var mediaDomains: [String] {
        switch self {
        case .instagramEmbed, .instagramPage:
            return ["fbcdn.net", "cdninstagram.com"]
        case .tiktokPage:
            return ["tiktok.com", "tiktokcdn.com", "tiktokcdn-us.com", "tiktokcdn-eu.com", "tiktokv.com", "ibytedtos.com", "byteoversea.com", "muscdn.com", "musical.ly"]
        case .tiktokFallback:
            return DocumentSocialMediaSource.tiktokPage.mediaDomains + ["tikwm.com"]
        case .youtubePage:
            return ["googlevideo.com"]
        }
    }

    public func permitsMedia(_ url: URL) -> Bool {
        return DocumentSocialMediaRequest.permits(url, domains: mediaDomains)
    }
}

public struct DocumentSocialMediaRequest {
    public static let maximumPageBytes = 16 * 1024 * 1024
    public static let maximumFileBytes: Int64 = 200 * 1024 * 1024
    public static let maximumBatchBytes: Int64 = 500 * 1024 * 1024
    public static let maximumAssets = 40
    public static let maximumAlternatives = 8
    public static let maximumURLBytes = 8192
    public static let maximumReplyBytes = 512 * 1024

    public let source: DocumentSocialMediaSource
    public let identifier: String
    public let body: Data

    public init?(source: DocumentSocialMediaSource, identifier: String, body: Data) {
        guard !body.isEmpty, body.count <= Self.maximumPageBytes,
              Self.validIdentifier(identifier, for: source) else { return nil }
        self.source = source
        self.identifier = identifier
        self.body = body
    }

    private static func validIdentifier(_ identifier: String, for source: DocumentSocialMediaSource) -> Bool {
        let validCode = (1...64).contains(identifier.utf8.count) && identifier.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
        switch source {
        case .tiktokPage, .tiktokFallback:
            return identifier.isEmpty || validCode
        case .youtubePage:
            return identifier.utf8.count == 11 && validCode
        default:
            return validCode
        }
    }

    public func encode() -> Data {
        var result = Data([1, source.rawValue, UInt8(identifier.utf8.count)])
        result.append(contentsOf: identifier.utf8)
        result.append(body)
        return result
    }

    public static func decode(_ data: Data) -> Self? {
        guard data.count > 3, data.count <= maximumPageBytes + 67,
              data[data.startIndex] == 1,
              let source = DocumentSocialMediaSource(rawValue: data[data.startIndex + 1]) else { return nil }
        let identifierStart = data.startIndex + 3
        let identifierEnd = identifierStart + Int(data[data.startIndex + 2])
        guard identifierEnd < data.endIndex,
              let identifier = String(data: data[identifierStart..<identifierEnd], encoding: .utf8) else { return nil }
        return .init(source: source, identifier: identifier, body: data[identifierEnd...])
    }

    public static func permits(_ url: URL, domains: [String]) -> Bool {
        guard url.absoluteString.utf8.count <= maximumURLBytes,
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.fragment == nil,
              var host = url.host?.lowercased(), host.utf8.count <= 253 else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) } &&
            host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                    label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
    }
}

public struct DocumentSocialMediaManifest: Codable, Equatable {
    public enum Outcome: String, Codable {
        case unavailable, restricted, video, adaptiveVideo, photos
    }

    public struct Asset: Codable, Equatable {
        public let url: URL
        public let alternatives: [URL]
        public let expectedSize: Int64?

        public init(url: URL, alternatives: [URL] = [], expectedSize: Int64? = nil) {
            self.url = url
            self.alternatives = alternatives
            self.expectedSize = expectedSize
        }
    }

    public let outcome: Outcome
    public let assets: [Asset]
    public let duration: Double?

    public init(outcome: Outcome, assets: [Asset] = [], duration: Double? = nil) {
        self.outcome = outcome
        self.assets = assets
        self.duration = duration
    }

    public func isValid(for source: DocumentSocialMediaSource) -> Bool {
        guard assets.count <= DocumentSocialMediaRequest.maximumAssets,
              duration.map({ $0.isFinite && $0 > 0 }) ?? true,
              assets.allSatisfy({ asset in
                  asset.alternatives.count <= DocumentSocialMediaRequest.maximumAlternatives &&
                      source.permitsMedia(asset.url) && asset.alternatives.allSatisfy(source.permitsMedia) &&
                      asset.expectedSize.map { (1...DocumentSocialMediaRequest.maximumFileBytes).contains($0) } != false
              }) else { return false }
        switch outcome {
        case .unavailable, .restricted:
            return assets.isEmpty && duration == nil
        case .video:
            return assets.count == 1 && (source != .youtubePage || (duration.map { $0 <= 180 } ?? false))
        case .adaptiveVideo:
            return source == .youtubePage && (2...3).contains(assets.count) && (duration.map { $0 <= 180 } ?? false)
        case .photos:
            return (source == .tiktokPage || source == .tiktokFallback) && !assets.isEmpty && duration == nil
        }
    }
}

public extension DocumentClient {
    @discardableResult
    func resolveSocialMedia(_ input: DocumentSocialMediaRequest, completion: @escaping (DocumentSocialMediaManifest?) -> Void) -> DocumentCancellation {
        return parseNativeValue(data: input.encode(), kind: .socialMediaManifest, decode: { data in
            guard data.count <= DocumentSocialMediaRequest.maximumReplyBytes,
                  let result = DocumentWire.decode(DocumentSocialMediaManifest.self, data: data),
                  result.isValid(for: input.source) else { return nil }
            return result
        }, completion: completion)
    }
}
