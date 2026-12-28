import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import DocumentXPC
import TelegramLinks

final class SocialMediaDownloadJob {
    typealias Manifest = DocumentSocialMediaManifest
    typealias Resolve = (DocumentSocialMediaRequest, @escaping (Manifest?) -> Void) -> (() -> Void)
    typealias CombineTracks = (URL, URL, URL, @escaping (Bool) -> Void) -> (() -> Void)

    enum Failure: Error, Equatable {
        case cancelled
        case restricted
        case unavailable
        case localIO
    }

    struct Media {
        enum Kind {
            case video
            case photos
        }

        let kind: Kind
        let files: [URL]
        let directory: URL

        func discard() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Page {
        let request: URLRequest
        let source: DocumentSocialMediaSource
        let hosts: [String]
        let identifier: String
    }

    private let link: OutgoingSocialMediaLink
    private let hasSlowMode: Bool
    private let resolve: Resolve
    private let combineTracks: CombineTracks?
    private let loader = SocialMediaNetworkLoader()
    private let queue = DispatchQueue(label: "org.telegram.social-media-download.job")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var resolvedTikTokID: String?
    private var started = false
    private var finished = false
    private var cancelWork: (() -> Void)?
    private var progress: ((Int64, Int64?) -> Void)?
    private var completion: ((Result<Media, Failure>) -> Void)?

    init(link: OutgoingSocialMediaLink, hasSlowMode: Bool, resolve: @escaping Resolve, combineTracks: CombineTracks?) {
        self.link = link
        self.hasSlowMode = hasSlowMode
        self.resolve = resolve
        self.combineTracks = combineTracks
    }

    func start(progress: @escaping (Int64, Int64?) -> Void, completion: @escaping (Result<Media, Failure>) -> Void) {
        queue.async {
            guard !self.started, !self.finished else { return }
            self.started = true
            self.progress = progress
            self.completion = completion
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            } catch {
                self.finish(.failure(.localIO))
                return
            }
            self.resolvePage(self.pages().makeIterator())
        }
    }

    func cancel() {
        queue.async {
            self.finish(.failure(.cancelled))
        }
    }

    private func pages() -> [Page] {
        switch link {
        case let .instagramVideo(code, url):
            let hosts = ["instagram.com"]
            guard let embed = URL(string: "https://www.instagram.com/reel/" + code + "/embed/captioned/") else { return [] }
            return [
                Page(request: URLRequest(url: embed), source: .instagramEmbed, hosts: hosts, identifier: code),
                Page(request: URLRequest(url: url), source: .instagramPage, hosts: hosts, identifier: code)
            ]
        case let .tiktok(url):
            let itemID = tiktokID(url) ?? ""
            let direct = Page(request: URLRequest(url: url), source: .tiktokPage, hosts: ["tiktok.com"], identifier: itemID)
            return [direct] + [tiktokFallback(url, itemID: itemID)].compactMap { $0 }
        case let .youtubeShort(id, url):
            let direct = Page(request: URLRequest(url: url), source: .youtubePage, hosts: ["youtube.com"], identifier: id)
            guard var fallback = URLComponents(string: "https://www.youtube.com/watch") else { return [direct] }
            fallback.queryItems = [URLQueryItem(name: "v", value: id)]
            return [direct] + (fallback.url.map {
                [Page(request: URLRequest(url: $0), source: .youtubePage, hosts: ["youtube.com"], identifier: id)]
            } ?? [])
        }
    }

    private func tiktokID(_ url: URL) -> String? {
        guard DocumentSocialMediaRequest.permits(url, domains: ["tiktok.com"]) else { return nil }
        let path = url.path.split(separator: "/")
        let id: String
        if path.count >= 3, path[0].hasPrefix("@"), path[1] == "video" || path[1] == "photo" {
            id = String(path[2])
        } else if path.count == 2, path[0] == "v", path[1].hasSuffix(".html") {
            id = String(path[1].dropLast(5))
        } else {
            return nil
        }
        return (10...25).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) } ? id : nil
    }

    private func tiktokFallback(_ url: URL, itemID: String) -> Page? {
        let source: URL?
        if itemID.isEmpty {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            source = components?.url
        } else {
            source = URL(string: "https://www.tiktok.com/@/video/" + itemID)
        }
        guard let source, var fallback = URLComponents(string: "https://www.tikwm.com/api/") else { return nil }
        fallback.queryItems = [URLQueryItem(name: "url", value: source.absoluteString)]
        return fallback.url.map { Page(request: URLRequest(url: $0), source: .tiktokFallback, hosts: ["tikwm.com"], identifier: itemID) }
    }

    private func resolvePage(_ pages: IndexingIterator<[Page]>) {
        guard !finished else { return }
        var remaining = pages
        guard let next = remaining.next() else {
            finish(.failure(.unavailable))
            return
        }
        let page: Page
        if next.source == .tiktokFallback, let id = resolvedTikTokID, case let .tiktok(url) = link {
            page = tiktokFallback(url, itemID: id) ?? next
        } else {
            page = next
        }
        let nextPages = remaining
        let temporaryPage = directory.appendingPathComponent(UUID().uuidString)
        loader.load(page.request, to: temporaryPage, allowedHosts: page.hosts, maximumBytes: Int64(DocumentSocialMediaRequest.maximumPageBytes)) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.finished else { return }
                switch result {
                case .failure(.restricted):
                    self.finish(.failure(.restricted))
                case .failure:
                    self.resolvePage(nextPages)
                case let .success(response):
                    self.parsePage(response, page: page, remaining: nextPages)
                }
            }
        }
    }

    private func parsePage(_ response: SocialMediaNetworkLoader.Response, page: Page, remaining: IndexingIterator<[Page]>) {
        let path = response.finalURL.path.lowercased()
        defer { try? FileManager.default.removeItem(at: response.file) }
        if path.hasPrefix("/login") || path.hasPrefix("/accounts/login") || path.hasPrefix("/challenge") {
            finish(.failure(.restricted))
            return
        }
        if page.source == .tiktokPage, let id = tiktokID(response.finalURL) {
            if !page.identifier.isEmpty, page.identifier != id {
                finish(.failure(.unavailable))
                return
            }
            resolvedTikTokID = id
        }
        let identifier = page.source == .tiktokPage ? (resolvedTikTokID ?? page.identifier) : page.identifier
        guard let bytes = try? Data(contentsOf: response.file),
              let input = DocumentSocialMediaRequest(source: page.source, identifier: identifier, body: bytes) else {
            resolvePage(remaining)
            return
        }
        cancelWork = resolve(input) { [weak self] manifest in
            guard let self else { return }
            self.queue.async {
                guard !self.finished else { return }
                self.cancelWork = nil
                guard let manifest, manifest.isValid(for: page.source), manifest.outcome != .unavailable else {
                    self.resolvePage(remaining)
                    return
                }
                if manifest.outcome == .restricted {
                    self.finish(.failure(.restricted))
                    return
                }
                self.download(manifest, source: page.source) { success in
                    if !success && !self.finished {
                        self.resolvePage(remaining)
                    }
                }
            }
        }
    }

    private func download(_ manifest: Manifest, source: DocumentSocialMediaSource, completion: @escaping (Bool) -> Void) {
        let photos = manifest.outcome == .photos
        let progressive = manifest.outcome == .adaptiveVideo && manifest.assets.count == 3 ? manifest.assets.last : nil
        let mux = manifest.outcome == .adaptiveVideo ? combineTracks : nil
        let assets: [Manifest.Asset]
        if manifest.outcome == .adaptiveVideo {
            if mux != nil {
                assets = Array(manifest.assets.prefix(2))
            } else if let progressive {
                assets = [progressive]
            } else {
                completion(false)
                return
            }
        } else {
            assets = Array(manifest.assets.prefix(photos && hasSlowMode ? 10 : DocumentSocialMediaRequest.maximumAssets))
        }
        let names = photos ? "jpg" : "mp4"
        downloadFiles(assets, next: 0, source: source, fileExtension: names, bytes: 0, files: []) { files in
            guard let files else {
                completion(false)
                return
            }
            guard let mux else {
                self.finish(.success(Media(kind: photos ? .photos : .video, files: files, directory: self.directory)))
                completion(true)
                return
            }
            let output = self.directory.appendingPathComponent(UUID().uuidString + ".mp4")
            self.cancelWork = mux(files[0], files[1], output) { success in
                self.queue.async {
                    guard !self.finished else { return }
                    self.cancelWork = nil
                    files.forEach { try? FileManager.default.removeItem(at: $0) }
                    if success {
                        self.finish(.success(Media(kind: .video, files: [output], directory: self.directory)))
                        completion(true)
                    } else if let progressive {
                        try? FileManager.default.removeItem(at: output)
                        self.download(Manifest(outcome: .video, assets: [progressive], duration: manifest.duration), source: source, completion: completion)
                    } else {
                        completion(false)
                    }
                }
            }
        }
    }

    private func downloadFiles(_ assets: [Manifest.Asset], next: Int, source: DocumentSocialMediaSource, fileExtension: String, bytes: Int64, files: [URL], completion: @escaping ([URL]?) -> Void) {
        guard !finished else { return }
        guard next < assets.count else {
            completion(files)
            return
        }
        let asset = assets[next]
        let destination = directory.appendingPathComponent(UUID().uuidString + "." + fileExtension)
        let limit = min(DocumentSocialMediaRequest.maximumFileBytes, DocumentSocialMediaRequest.maximumBatchBytes - bytes)
        let fullSize = assets.reduce(Optional(0 as Int64)) { sum, asset -> Int64? in
            guard let sum, let size = asset.expectedSize, size <= Int64.max - sum else { return nil }
            return sum + size
        }
        downloadFile([asset.url] + asset.alternatives, source: source, to: destination, maximumBytes: limit, bytes: bytes, fullSize: fullSize) { response in
            guard let response else {
                files.forEach { try? FileManager.default.removeItem(at: $0) }
                completion(nil)
                return
            }
            self.downloadFiles(assets, next: next + 1, source: source, fileExtension: fileExtension, bytes: bytes + response.size, files: files + [response.file], completion: completion)
        }
    }

    private func downloadFile(_ urls: [URL], source: DocumentSocialMediaSource, to file: URL, maximumBytes: Int64, bytes: Int64, fullSize: Int64?, completion: @escaping (SocialMediaNetworkLoader.Response?) -> Void) {
        guard !finished else { return }
        guard let url = urls.first else {
            completion(nil)
            return
        }
        loader.load(URLRequest(url: url), to: file, allowedHosts: source.mediaDomains, maximumBytes: maximumBytes, progress: { [weak self] received, _ in
            guard let self else { return }
            self.queue.async { self.progress?(bytes + received, fullSize) }
        }) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.finished else { return }
                switch result {
                case let .success(response):
                    completion(response)
                case .failure(.restricted(403)), .failure(.status(404)), .failure(.status(410)):
                    self.downloadFile(Array(urls.dropFirst()), source: source, to: file, maximumBytes: maximumBytes, bytes: bytes, fullSize: fullSize, completion: completion)
                case .failure(.restricted):
                    self.finish(.failure(.restricted))
                case .failure:
                    completion(nil)
                }
            }
        }
    }

    private func finish(_ result: Result<Media, Failure>) {
        guard !finished else { return }
        finished = true
        cancelWork?()
        cancelWork = nil
        loader.finish()
        let callback = completion
        completion = nil
        progress = nil
        if case .failure = result {
            try? FileManager.default.removeItem(at: directory)
        }
        callback?(result)
    }
}
