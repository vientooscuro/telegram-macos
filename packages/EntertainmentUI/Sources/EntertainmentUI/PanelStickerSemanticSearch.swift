import DocumentXPC
import Foundation
import Postbox
import StickerSemanticIndex
import SwiftSignalKit
import TelegramCore

final class PanelStickerSemanticSearch {
    private struct Collection: Equatable {
        let revision: Int
        let files: [MediaId: TelegramMediaFile.Accessor]

        static func == (lhs: Collection, rhs: Collection) -> Bool { lhs.revision == rhs.revision }
    }

    private struct Index: Equatable {
        let revision: Int
        let contents: DocumentStickerIndex

        static func == (lhs: Index, rhs: Index) -> Bool { lhs.revision == rhs.revision }
    }

    private struct CandidateKey: Equatable {
        let collection: Int
        let index: Int
        let script: StickerScript
        let usePrimary: Bool
        let withVectors: Bool
        let premiumIsBlocked: Bool
    }

    private let account: Account
    private let queue = Queue(name: "PanelStickerSemanticSearch", qos: .utility)
    private let embedder = StickerTextEmbedderFactory.make()
    private let files = ValuePromise(Collection(revision: 0, files: [:]))
    private let index = ValuePromise<Index?>(nil)
    private let collection = MetaDisposable()
    private let validation = MetaDisposable()
    private var started = false
    private var collectionRevision = 0
    private var indexRevision = 0
    private var validationRevision = 0
    private var cachedCandidates: [(CandidateKey, [StickerRankCandidate])] = []

    init(account: Account) {
        self.account = account
    }

    deinit {
        collection.dispose()
        validation.dispose()
    }

    func search(_ query: String, languageCode: String, premiumIsBlocked: Bool) -> Signal<[TelegramMediaFile], NoError> {
        let tokens = StickerTextTokenizer.tokens(in: query)
        guard tokens.contains(where: { $0.count > 1 }), let script = StickerScript.detect(in: query) else { return .single([]) }
        beginIfNeeded()
        let primary = script == StickerScript.forLanguageCode(languageCode)
        return combineLatest(files.get(), index.get())
        |> mapToSignal { [weak self] collection, index -> Signal<[TelegramMediaFile], NoError> in
            guard let self, let index, !collection.files.isEmpty else { return .single([]) }
            return self.rank(query, tokens: tokens, script: script, primary: primary, collection: collection, index: index, premiumIsBlocked: premiumIsBlocked)
        }
    }

    func importDirectory(_ directory: URL, completion: @escaping (Bool) -> Void) {
        beginIfNeeded()
        queue.async { [weak self] in
            guard let self, let metadata = Self.read(directory.appendingPathComponent("index.json"), limit: DocumentStickerIndexWire.maximumMetadataBytes),
                  let vectors = Self.read(directory.appendingPathComponent("vectors.bin"), limit: DocumentLimits.maximumInputBytes - metadata.count - 4) else {
                Queue.mainQueue().async { completion(false) }
                return
            }
            self.load(metadata: metadata, vectors: vectors, persist: true, completion: completion)
        }
    }

    private func rank(_ query: String, tokens: [String], script: StickerScript, primary: Bool, collection: Collection, index: Index, premiumIsBlocked: Bool) -> Signal<[TelegramMediaFile], NoError> {
        Signal { [weak self] subscriber in
            guard let self else { subscriber.putCompletion(); return EmptyDisposable }
            let cancelled = Atomic(value: false)
            self.queue.justDispatchWithQoS(qos: .userInitiated) { [weak self] in
                guard let self, !cancelled.with({ $0 }) else { return }
                let queryVector = self.embedder.embed(query, script: script)
                let withVectors = queryVector != nil && index.contents.dimension == self.embedder.dimension && index.contents.modelRevision == self.embedder.modelRevision
                let key = CandidateKey(collection: collection.revision, index: index.revision, script: script, usePrimary: primary, withVectors: withVectors, premiumIsBlocked: premiumIsBlocked)
                let candidates = self.candidates(collection: collection, index: index.contents, key: key)
                guard !cancelled.with({ $0 }) else { return }
                let ranked = StickerRanker.rank(queryVector: withVectors ? queryVector : nil, queryTokens: tokens, candidates: candidates, threshold: 0.35, limit: 60)
                    .compactMap { result in
                        let id = MediaId(namespace: result.fileId.namespace, id: result.fileId.id)
                        return collection.files[id]?._parse()
                    }
                guard !cancelled.with({ $0 }) else { return }
                subscriber.putNext(ranked)
                subscriber.putCompletion()
            }
            return ActionDisposable { _ = cancelled.swap(true) }
        }
    }

    private func candidates(collection: Collection, index: DocumentStickerIndex, key: CandidateKey) -> [StickerRankCandidate] {
        if let position = cachedCandidates.firstIndex(where: { $0.0 == key }) {
            let cached = cachedCandidates.remove(at: position)
            cachedCandidates.append(cached)
            return cached.1
        }
        let ranked: [StickerRankCandidate] = index.records.compactMap { record in
            guard record.revision == StickerIndexRevision.current else { return nil }
            let id = MediaId(namespace: record.fileId.namespace, id: record.fileId.id)
            guard let sticker = collection.files[id], !key.premiumIsBlocked || !sticker.isPremiumSticker else { return nil }
            let usePrimary = key.usePrimary && !record.captionPrimary.isEmpty
            let row = usePrimary ? record.primaryRow : (key.script == .latin ? record.englishRow : -1)
            let caption = usePrimary ? record.captionPrimary : (key.script == .latin ? record.captionEnglish : "")
            let tags = StickerTextTokenizer.searchTerms(caption: caption, tags: record.tags)
            let rankId = StickerRankFileId(namespace: id.namespace, id: id.id)
            return StickerRankCandidate(fileId: rankId, vector: key.withVectors ? Self.vector(in: index, row: row) : nil, tags: tags)
        }
        if cachedCandidates.count == 2 { cachedCandidates.removeFirst() }
        cachedCandidates.append((key, ranked))
        return ranked
    }

    private var cacheURL: URL {
        URL(fileURLWithPath: account.basePath, isDirectory: true).appendingPathComponent("sticker-semantic-index", isDirectory: false)
    }

    private func beginIfNeeded() {
        guard !started else { return }
        started = true
        queue.async { [weak self] in
            guard let self, let data = Self.read(self.cacheURL, limit: DocumentLimits.maximumInputBytes),
                  let input = DocumentStickerIndexWire.parts(data) else { return }
            self.load(metadata: input.metadata, vectors: input.vectors, persist: false, completion: { _ in })
        }
    }

    private func beginCollectionObservation() {
        let recent = Namespaces.OrderedItemList.CloudRecentStickers
        let saved = Namespaces.OrderedItemList.CloudSavedStickers
        let collections = account.postbox.itemCollectionsView(orderedItemListCollectionIds: [saved, recent], namespaces: [Namespaces.ItemCollection.CloudStickerPacks], aroundIndex: nil, count: 12000)
        collection.set((collections |> deliverOn(queue)).start(next: { [weak self] view in
            guard let self else { return }
            self.collectionRevision += 1
            self.files.set(Collection(revision: self.collectionRevision, files: Self.stickers(in: view)))
        }))
    }

    private func load(metadata: Data, vectors: Data, persist: Bool, completion: @escaping (Bool) -> Void) {
        validationRevision += 1
        let revision = validationRevision
        let request = DocumentClient.shared.parseStickerIndex(metadata: metadata, vectors: vectors) { [weak self] loaded in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.validationRevision == revision else { return }
                guard let loaded, !loaded.records.isEmpty else {
                    Queue.mainQueue().async { completion(false) }
                    return
                }
                if persist {
                    do {
                        guard let data = DocumentStickerIndexWire.request(metadata: metadata, vectors: vectors) else {
                            Queue.mainQueue().async { completion(false) }
                            return
                        }
                        try data.write(to: self.cacheURL, options: .atomic)
                    } catch {
                        Queue.mainQueue().async { completion(false) }
                        return
                    }
                }
                if self.indexRevision == 0 { self.beginCollectionObservation() }
                self.indexRevision += 1
                self.index.set(Index(revision: self.indexRevision, contents: loaded))
                Queue.mainQueue().async { completion(true) }
            }
        }
        validation.set(request.map { cancellation in ActionDisposable { cancellation.cancel() } })
    }

    private static func read(_ url: URL, limit: Int) -> Data? {
        guard limit >= 0, let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= limit,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { file.closeFile() }
        let data = file.readData(ofLength: size + 1)
        return data.count == size ? data : nil
    }

    private static func stickers(in view: ItemCollectionsView) -> [MediaId: TelegramMediaFile.Accessor] {
        var files: [MediaId: TelegramMediaFile.Accessor] = [:]
        for list in view.orderedItemListsViews {
            for item in list.items {
                if let saved = item.contents.get(SavedStickerItem.self) {
                    files[saved.file.fileId] = saved.file
                } else if let recent = item.contents.get(RecentMediaItem.self) {
                    files[recent.media.fileId] = recent.media
                }
            }
        }
        for entry in view.entries {
            if let item = entry.item as? StickerPackItem { files[item.file.fileId] = item.file }
        }
        return files
    }

    private static func vector(in index: DocumentStickerIndex, row: Int32) -> [Float]? {
        guard row >= 0, row < index.rowCount else { return nil }
        let width = Int(index.dimension)
        let start = Int(row) * width * MemoryLayout<Float>.size
        var vector = [Float](repeating: 0, count: width)
        _ = vector.withUnsafeMutableBytes { index.vectors.copyBytes(to: $0, from: start..<(start + $0.count)) }
        return vector
    }
}
