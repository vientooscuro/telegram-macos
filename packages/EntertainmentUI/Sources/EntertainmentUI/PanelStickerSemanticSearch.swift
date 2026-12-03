import CoreGraphics
import Darwin
import DocumentXPC
import Foundation
import Postbox
import StickerSemanticIndex
import SwiftSignalKit
import TelegramCore

struct PanelStickerCollectionSnapshot {
    let files: [TelegramMediaFile]
    let mayBeTruncated: Bool
}

struct PanelStickerSearchOutcome {
    let files: [TelegramMediaFile]
    let failed: Bool
    let truncated: Bool

    init(files: [TelegramMediaFile], failed: Bool, truncated: Bool = false) {
        self.files = files
        self.failed = failed
        self.truncated = truncated
    }
}

struct PanelStickerVersionedIndex {
    let indexes: [PanelStickerPageHeader]
    let revision: Int
}

enum PanelStickerRebuildResult {
    case success
    case backupLimit
    case failure
}

struct PanelStickerJSONLImportResult {
    let imported: Int
    let rejected: Int
    let unmatched: Int
    let completed: Bool
    let collectionTruncated: Bool
    var publicationUncertain = false
    var cancelled = false
    var modelUnavailable = false
    var sourceIdentity: DocumentStickerJSONLIdentity? = nil
}

final class PanelStickerSemanticSearch {
    private static let owners = PanelStickerAccountOwnerRegistry<PanelStickerSemanticSearch>()

    static func shared(account: Account) -> PanelStickerSemanticSearch? {
        let scope = URL(fileURLWithPath: account.basePath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        return owners.acquire(scope: scope, identity: account) { PanelStickerSemanticSearch(account: account) }
    }

    private struct Collection: Equatable {
        let revision: Int
        let files: [MediaId: TelegramMediaFile.Accessor]
        let order: [MediaId]
        let mayBeTruncated: Bool

        static func == (lhs: Collection, rhs: Collection) -> Bool { lhs.revision == rhs.revision }
    }

    private struct Index: Equatable {
        let revision: Int
        let contents: [DocumentStickerIndex]
        var paged: PagedIndex? = nil

        static func == (lhs: Index, rhs: Index) -> Bool { lhs.revision == rhs.revision }
    }

    private struct PagedIndex {
        let snapshot: PanelStickerAtomicPages.Snapshot
        let manifest: DocumentStickerPageManifest
    }

    private struct CandidateKey: Equatable {
        let collection: Int
        let index: Int
        let script: StickerScript
        let language: String
        let usePrimary: Bool
        let withVectors: Bool
        let premiumIsBlocked: Bool
    }

    private struct DeferredImport {
        let metadata: FileHandle
        let vectors: FileHandle
        let completion: (Bool) -> Void
    }

    private final class PageValidationState {
        var pages: [PanelStickerPageHeader] = []
        var ids = Set<DocumentStickerIndex.Record.FileID>()
    }

    private let account: Account
    private let queue = Queue(name: "PanelStickerSemanticSearch", qos: .utility)
    private let embedder = StickerTextEmbedderFactory.make()
    private let files = ValuePromise(Collection(revision: 0, files: [:], order: [], mayBeTruncated: false))
    private let index = ValuePromise<Index?>(nil)
    private let cacheFailure = ValuePromise(false, ignoreRepeated: true)
    private let collection = MetaDisposable()
    private let validation = MetaDisposable()
    private let jsonlRequest = MetaDisposable()
    private let jsonlCollection = MetaDisposable()
    private var jsonlImporting = false
    private var automaticJSONLEnabled = false
    private var automaticJSONLGeneration = 0
    private var automaticJSONLActive = false
    private var automaticJSONLLease: PanelStickerJSONLInbox.Lease?
    private let automaticJSONLPermit = Atomic<PanelStickerWorkerWritePermit?>(value: nil)
    private var deferredJSONL: (() -> Void)?
    private let importRevisionValue = ValuePromise<Int>(0, ignoreRepeated: true)
    private var started = false
    private var collectionStarted = false
    private var collectionRevision = 0
    private var indexRevision = 0
    private var validationRevision = 0
    private var importRevision = 0
    private var loadedIndex: DocumentStickerIndex?
    private var loadedShards: [DocumentStickerIndex?]?
    private var shardSnapshot: PanelStickerAtomicShards.Snapshot?
    private var pageSnapshot: PanelStickerAtomicPages.Snapshot?
    private var pageIdentity: PanelStickerAtomicShards.Identity?
    private var pageManifest: DocumentStickerPageManifest?
    private var loadedPages: PanelStickerPageCatalog?
    private var unverifiedIdentity: PanelStickerAtomicShards.Identity?
    private var cacheReady = false
    private var cacheFailed = false {
        didSet { if cacheFailed != oldValue { cacheFailure.set(cacheFailed) } }
    }
    private var pendingValidation: ((Bool) -> Void)?
    private var deferredImports: [DeferredImport] = []
    private let recoveryGate = PanelStickerRecoveryGate()
    private var worker: PanelStickerIndexWorker?
    private let frameExporter = PanelStickerFrameExporter()

    private init(account: Account) {
        self.account = account
    }

    func owns(account: Account) -> Bool {
        self.account === account
    }

    static func supports(query: String) -> Bool {
        StickerTextTokenizer.tokens(in: query).contains(where: { $0.count > 1 }) && StickerScript.detect(in: query) != nil
    }

    deinit {
        collection.dispose()
        validation.dispose()
        jsonlRequest.dispose()
        jsonlCollection.dispose()
        deferredJSONL?()
        if let completion = pendingValidation {
            Queue.mainQueue().async { completion(false) }
        }
        for pending in deferredImports {
            Queue.mainQueue().async { pending.completion(false) }
        }
        recoveryGate.cancel { completion in
            Queue.mainQueue().async { completion(.failure(PanelStickerAtomicShardsError.unavailable)) }
        }
    }

    func search(_ query: String, languageCode: String, premiumIsBlocked: Bool) -> Signal<PanelStickerSearchOutcome, NoError> {
        let tokens = StickerTextTokenizer.tokens(in: query)
        guard tokens.contains(where: { $0.count > 1 }), let script = StickerScript.detect(in: query) else { return .single(PanelStickerSearchOutcome(files: [], failed: false)) }
        beginIfNeeded()
        let primary = script == StickerScript.forLanguageCode(languageCode)
        return combineLatest(files.get(), index.get(), cacheFailure.get())
        |> mapToSignal { [weak self] collection, index, failed -> Signal<PanelStickerSearchOutcome, NoError> in
            guard let self, let index, !collection.files.isEmpty, !failed else { return .single(PanelStickerSearchOutcome(files: [], failed: failed, truncated: collection.mayBeTruncated)) }
            return self.rank(query, tokens: tokens, script: script, language: languageCode, primary: primary, collection: collection, index: index, premiumIsBlocked: premiumIsBlocked)
        }
    }

    func retryIndex() {
        beginIfNeeded()
        queue.async { [self] in
            guard self.cacheFailed, self.pendingValidation == nil else { return }
            self.cacheReady = false
            self.recoveryGate.beginLoading()
            self.loadInitialCache()
        }
    }

    func importDirectory(_ directory: URL, completion: @escaping (Bool) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            guard self.cacheReady || self.deferredImports.isEmpty else {
                Queue.mainQueue().async { completion(false) }
                return
            }
            guard let metadata = Self.openInput(directory.appendingPathComponent("index.json")),
                  let vectors = Self.openInput(directory.appendingPathComponent("vectors.bin")) else {
                Queue.mainQueue().async { completion(false) }
                return
            }
            if self.cacheReady {
                self.loadImport(metadata: metadata, vectors: vectors, imported: true, completion: completion)
            } else if self.deferredImports.isEmpty {
                self.deferredImports.append(DeferredImport(metadata: metadata, vectors: vectors, completion: completion))
            } else {
                Queue.mainQueue().async { completion(false) }
            }
        }
    }

    func importJSONL(_ url: URL, expectedIdentity: DocumentStickerJSONLIdentity? = nil, permit: PanelStickerWorkerWritePermit? = nil, completion: @escaping (PanelStickerJSONLImportResult) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            let scoped = url.startAccessingSecurityScopedResource()
            let file = Self.openInput(url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            guard !self.jsonlImporting, (permit != nil || !self.automaticJSONLActive), let file else {
                Queue.mainQueue().async { completion(.init(imported: 0, rejected: 0, unmatched: 0, completed: false, collectionTruncated: false, cancelled: permit?.isActive == false)) }
                return
            }
            var sourceIdentity = expectedIdentity
            var lease: PanelStickerJSONLInbox.Lease?
            if permit == nil, url.standardizedFileURL == self.automaticJSONLURL?.standardizedFileURL {
                do {
                    guard let identity = Self.jsonlIdentity(file), let acquired = try self.automaticJSONLInbox.acquire() else { throw CocoaError(.fileReadUnknown) }
                    lease = acquired
                    let state = try self.automaticJSONLInbox.begin(identity)
                    if state != .started { try self.automaticJSONLInbox.interrupt(identity) }
                    sourceIdentity = identity
                } catch {
                    Queue.mainQueue().async { completion(.init(imported: 0, rejected: 0, unmatched: 0, completed: false, collectionTruncated: false)) }
                    return
                }
            }
            let done = { [self, file, lease, sourceIdentity] (result: PanelStickerJSONLImportResult) in
                if lease != nil, let expected = sourceIdentity,
                   let current = Self.jsonlIdentity(file), PanelStickerJSONLInbox.matchesReceipt(source: expected, current: current),
                   result.sourceIdentity == nil || result.sourceIdentity == expected {
                    let status = PanelStickerJSONLInbox.terminalStatus(imported: result.imported, completed: result.completed, uncertain: result.publicationUncertain, cancelled: result.cancelled, modelUnavailable: result.modelUnavailable)
                    try? self.automaticJSONLInbox.finish(expected, status: status, imported: result.imported, rejected: result.rejected, unmatched: result.unmatched)
                }
                withExtendedLifetime(lease) { completion(result) }
            }
            self.jsonlImporting = true
            let start = { [weak self, file] in
                guard let self, permit?.isActive != false, self.cacheReady, !self.cacheFailed, self.pendingValidation == nil else {
                    self?.jsonlImporting = false
                    Queue.mainQueue().async { done(.init(imported: 0, rejected: 0, unmatched: 0, completed: false, collectionTruncated: false, cancelled: permit?.isActive == false)) }
                    return
                }
                self.startCollectionIfNeeded()
                self.jsonlCollection.set((self.files.get() |> filter { $0.revision > 0 } |> take(1) |> deliverOn(self.queue)).start(next: { [self, file] collection in
                    self.jsonlCollection.set(nil)
                    guard !collection.mayBeTruncated else {
                        self.jsonlImporting = false
                        Queue.mainQueue().async { done(.init(imported: 0, rejected: 0, unmatched: 0, completed: false, collectionTruncated: true, cancelled: permit?.isActive == false)) }
                        return
                    }
                    self.readJSONL(file, collection: collection, expectedIdentity: sourceIdentity, permit: permit, completion: done)
                }))
            }
            if self.cacheReady {
                start()
            } else {
                self.deferredJSONL = start
            }
        }
    }

    private func readJSONL(_ file: FileHandle, collection: Collection, expectedIdentity: DocumentStickerJSONLIdentity?, permit: PanelStickerWorkerWritePermit?, completion: @escaping (PanelStickerJSONLImportResult) -> Void) {
        var progress = PanelStickerJSONLProgress()
        var rejected = 0
        var unmatched = 0
        var expected = expectedIdentity
        var offset: Int64 = 0
        var preservedOriginal = false
        var modelUnavailable = false
        var finished = false
        func finish(_ success: Bool) {
            guard !finished else { return }
            finished = true
            self.jsonlRequest.set(nil)
            self.jsonlImporting = false
            if progress.imported > 0 || progress.publicationUncertain {
                self.importRevision += 1
                self.importRevisionValue.set(self.importRevision)
            }
            let result = PanelStickerJSONLImportResult(imported: progress.imported, rejected: rejected, unmatched: unmatched, completed: success, collectionTruncated: false, publicationUncertain: progress.publicationUncertain, cancelled: permit?.isActive == false, modelUnavailable: modelUnavailable, sourceIdentity: expected)
            Queue.mainQueue().async { completion(result) }
        }
        func readNext() {
            guard permit?.isActive != false else { finish(false); return }
            guard self.collectionRevision == collection.revision else { finish(false); return }
            let request = DocumentClient.shared.parseStickerJSONL(file: file, offset: offset, expected: expected) { [self, file] batch in
                self.queue.async { [self, file] in
                    guard permit?.isActive != false, let batch, self.collectionRevision == collection.revision else { finish(false); return }
                    expected = batch.identity
                    offset = batch.nextOffset
                    rejected += batch.rejected
                    let selection = PanelStickerJSONLSelection.select(batch.records) { id in
                        collection.files[MediaId(namespace: id.namespace, id: id.id)] != nil
                    }
                    let selected = selection.records
                    unmatched += selection.unmatched
                    guard !selected.isEmpty else {
                        if batch.complete { finish(true) } else { readNext() }
                        return
                    }
                    let page = self.loadedPages?.pages.first
                    let old = self.loadedIndex ?? self.loadedShards?.compactMap { $0 }.first
                    let storedDimension = page.map { Int($0.dimension) } ?? old.map { Int($0.dimension) }
                    let storedRevision = page.map { Int($0.modelRevision) } ?? old.map { Int($0.modelRevision) }
                    guard preservedOriginal || (self.loadedIndex == nil && self.loadedShards == nil) || (self.pageSnapshot != nil && self.pageManifest != nil) else { finish(false); return }
                    self.embedder.prepareAssets()
                    let dimension = storedDimension ?? max(0, self.embedder.dimension)
                    let revision = storedRevision ?? (dimension > 0 ? self.embedder.modelRevision : 0)
                    guard dimension > 0, revision > 0, self.embedder.dimension == dimension, self.embedder.modelRevision == revision else { finish(false); return }
                    let now = Int32(clamping: Int64(Date().timeIntervalSince1970))
                    var updates: [PanelStickerIndexUpdate] = []
                    for (id, record) in selected {
                        let description = StickerDescription(captionPrimary: record.captionPrimary, captionEnglish: record.captionEnglish, tags: record.tags, hasText: record.hasText)
                        guard let vectors = PanelStickerJSONLEmbeddings.make(primary: record.captionPrimary, english: record.captionEnglish, tags: record.tags, embed: { self.embedder.embed($0, script: $1) }) else {
                            modelUnavailable = true
                            finish(false)
                            return
                        }
                        updates.append(PanelStickerIndexUpdate(id: StickerRankFileId(namespace: id.namespace, id: id.id), description: description, primaryLanguage: nil, timestamp: now, primary: vectors.primary, english: vectors.english))
                    }
                    self.saveDescriptions(updates, dimension: dimension, modelRevision: revision, expectedRevision: self.indexRevision, expectedCollectionRevision: collection.revision, preservePrevious: !preservedOriginal, permit: permit ?? PanelStickerWorkerWritePermit()) { result in
                        self.queue.async { [self, file] in
                            guard progress.record(result, count: updates.count) else { finish(false); return }
                            preservedOriginal = true
                            if batch.complete { finish(true) } else { readNext() }
                        }
                    }
                }
            }
            self.jsonlRequest.set(ActionDisposable { request.cancel() })
        }
        readNext()
    }

    private var automaticJSONLURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("StickerSemanticIndex", isDirectory: true)
            .appendingPathComponent("\(account.peerId.toInt64())", isDirectory: true)
            .appendingPathComponent("import.jsonl")
    }

    private var automaticJSONLInbox: PanelStickerJSONLInbox {
        PanelStickerJSONLInbox(root: URL(fileURLWithPath: account.basePath, isDirectory: true).appendingPathComponent("sticker-jsonl-receipts", isDirectory: true))
    }

    func setAutomaticJSONLEnabled(_ enabled: Bool) {
        if enabled { beginIfNeeded() }
        else { automaticJSONLPermit.with { $0?.cancel() } }
        queue.async { [weak self] in
            guard let self, self.automaticJSONLEnabled != enabled else { return }
            self.automaticJSONLEnabled = enabled
            if !enabled { self.automaticJSONLPermit.with { $0?.cancel() } }
            self.automaticJSONLGeneration += 1
            if enabled {
                if let directory = self.automaticJSONLURL?.deletingLastPathComponent() { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
                self.pollAutomaticJSONL(generation: self.automaticJSONLGeneration)
            }
        }
    }

    func automaticJSONLStatus(completion: @escaping (URL?, PanelStickerJSONLInbox.Receipt?) -> Void) {
        queue.async { [self] in
            let url = self.automaticJSONLURL
            let identity = url.flatMap { Self.openInput($0) }.flatMap { Self.jsonlIdentity($0) }
            let status = identity.flatMap { try? self.automaticJSONLInbox.status($0) }
            let isActive = self.automaticJSONLPermit.with { $0?.isActive == true }
            let current = self.automaticJSONLActive && isActive ? PanelStickerJSONLInbox.Receipt(status: .started, imported: 0, rejected: 0, unmatched: 0) : status
            Queue.mainQueue().async { completion(url, current) }
        }
    }

    private func pollAutomaticJSONL(generation: Int) {
        guard automaticJSONLEnabled, generation == automaticJSONLGeneration else { return }
        queue.after(30) { [weak self] in self?.pollAutomaticJSONL(generation: generation) }
        guard cacheReady, !cacheFailed, pendingValidation == nil, !jsonlImporting, !automaticJSONLActive,
              let url = automaticJSONLURL, let file = Self.openInput(url), let identity = Self.jsonlIdentity(file),
              (try? automaticJSONLInbox.status(identity)) == nil else { return }
        embedder.prepareAssets()
        guard embedder.dimension > 0, embedder.embed("sticker search", script: .latin) != nil,
              let lease = try? automaticJSONLInbox.acquire(),
              (try? automaticJSONLInbox.begin(identity)) == .started else { return }
        automaticJSONLLease = lease
        automaticJSONLActive = true
        let permit = PanelStickerWorkerWritePermit()
        _ = automaticJSONLPermit.swap(permit)
        importJSONL(url, expectedIdentity: identity, permit: permit) { [weak self] result in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self else { return }
                let status = PanelStickerJSONLInbox.terminalStatus(imported: result.imported, completed: result.completed, uncertain: result.publicationUncertain, cancelled: result.cancelled, modelUnavailable: result.modelUnavailable)
                try? self.automaticJSONLInbox.finish(identity, status: status, imported: result.imported, rejected: result.rejected, unmatched: result.unmatched)
                _ = self.automaticJSONLPermit.swap(nil)
                self.automaticJSONLLease = nil
                self.automaticJSONLActive = false
            }
        }
    }

    private static func jsonlIdentity(_ file: FileHandle) -> DocumentStickerJSONLIdentity? {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (0...off_t(DocumentStickerJSONLLimits.maximumFileBytes)).contains(info.st_size) else { return nil }
        return DocumentStickerJSONLIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino), size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }

    func saveDescriptions(_ updates: [PanelStickerIndexUpdate], dimension: Int, modelRevision: Int, expectedRevision: Int, expectedCollectionRevision: Int? = nil, preservePrevious: Bool = false, permit: PanelStickerWorkerWritePermit, completion: @escaping (Result<Void, Error>) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            if let readyError = self.indexReadinessError {
                Queue.mainQueue().async { completion(.failure(readyError)) }
                return
            }
            guard self.indexRevision == expectedRevision, expectedCollectionRevision == nil || self.collectionRevision == expectedCollectionRevision else {
                Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.conflict)) }
                return
            }
            if let catalog = self.loadedPages, let snapshot = self.pageSnapshot, let manifest = self.pageManifest, let identity = self.pageIdentity {
                self.savePages(catalog, snapshot: snapshot, manifest: manifest, identity: identity, updates: updates, dimension: dimension, modelRevision: modelRevision, expectedCollectionRevision: expectedCollectionRevision, preservePrevious: preservePrevious, permit: permit, completion: completion)
                return
            }
            if let shards = self.loadedShards, let snapshot = self.shardSnapshot {
                do {
                    let indexes = shards.compactMap { $0 }
                    let prepared = try self.pageStore.prepare(expected: snapshot.identity()) { emit in
                        try withoutActuallyEscaping(emit) { output in
                            try PanelStickerPageUpdates.forEachPage(indexes: indexes, updates: updates, dimension: dimension, modelRevision: modelRevision) { page in
                                switch page {
                                case let .existing(position):
                                    try PanelStickerPagePartition.forEachPage(indexes[position]) { try output(.data($0)) }
                                case let .data(bytes): try output(.data(bytes))
                                }
                            }
                        }
                    }
                    let onError = self.beginSaveValidation(completion)
                    self.publishPages(prepared, imported: false, retainPrevious: true, revision: self.validationRevision, permit: permit, onError: onError, expectedCollectionRevision: expectedCollectionRevision)
                } catch {
                    Queue.mainQueue().async { completion(.failure(error)) }
                }
                return
            }
            do {
                let indexes = self.loadedIndex.map { [$0] } ?? []
                let prepared = try self.pageStore.prepare(expected: nil) { emit in
                    try withoutActuallyEscaping(emit) { output in
                        try PanelStickerPageUpdates.forEachPage(indexes: indexes, updates: updates, dimension: dimension, modelRevision: modelRevision) { page in
                            switch page {
                            case let .existing(position): try PanelStickerPagePartition.forEachPage(indexes[position]) { try output(.data($0)) }
                            case let .data(bytes): try output(.data(bytes))
                            }
                        }
                    }
                }
                let onError = self.beginSaveValidation(completion)
                self.publishPages(prepared, imported: false, retainPrevious: true, revision: self.validationRevision, permit: permit, onError: onError, expectedCollectionRevision: expectedCollectionRevision)
            } catch {
                Queue.mainQueue().async { completion(.failure(error)) }
            }
        }
    }

    private func savePages(_ catalog: PanelStickerPageCatalog, snapshot: PanelStickerAtomicPages.Snapshot, manifest: DocumentStickerPageManifest, identity: PanelStickerAtomicShards.Identity, updates: [PanelStickerIndexUpdate], dimension: Int, modelRevision: Int, expectedCollectionRevision: Int?, preservePrevious: Bool, permit: PanelStickerWorkerWritePermit, completion: @escaping (Result<Void, Error>) -> Void) {
        do {
            guard catalog.pages.count == manifest.pages.count, catalog.pages.allSatisfy({ Int($0.dimension) == dimension && Int($0.modelRevision) == modelRevision }) else { throw PanelStickerIndexBuilderError.incompatibleModel }
            let plan = try PanelStickerPageMutationPlan(catalog: catalog, updates: updates)
            let scratch = try PanelStickerReembeddingScratch()
            let onError = beginSaveValidation(completion)
            let revision = validationRevision
            let positions = plan.byPage.keys.sorted()
            var replacements: [Int: [Int?]] = [:]
            var initial: [Int] = []
            func append(_ page: PanelStickerPageUpdates.Page, to output: inout [Int?]) throws {
                switch page {
                case .existing: output.append(nil)
                case let .data(bytes):
                    let position = scratch.count
                    try scratch.append(bytes)
                    output.append(position)
                }
            }
            if !plan.initial.isEmpty {
                var values: [Int?] = []
                try PanelStickerPageUpdates.forEachPage(indexes: [], updates: plan.initial, dimension: dimension, modelRevision: modelRevision) { try append($0, to: &values) }
                initial = values.compactMap { $0 }
            }
            func process(_ offset: Int) {
                guard self.validationRevision == revision else { return }
                if offset == positions.count {
                    do {
                        let prepared = try self.pageStore.prepare(expected: identity) { emit in
                            for position in catalog.pages.indices {
                                if let values = replacements[position] {
                                    for value in values {
                                        if let value { try emit(.data(scratch.read(value))) }
                                        else { try emit(.reference(snapshot, position, manifest.pages[position])) }
                                    }
                                } else {
                                    try emit(.reference(snapshot, position, manifest.pages[position]))
                                }
                            }
                            for position in initial { try emit(.data(scratch.read(position))) }
                        }
                        self.publishPages(prepared, imported: false, retainPrevious: false, revision: revision, permit: permit, preservePrevious: preservePrevious ? (snapshot, manifest) : nil, onError: onError, expectedCollectionRevision: expectedCollectionRevision)
                    } catch { self.finishValidation(false) }
                    return
                }
                let position = positions[offset]
                do {
                    let file = try snapshot.openPage(position)
                    let descriptor = manifest.pages[position]
                    let request = DocumentClient.shared.parseStickerPage(file: file, length: descriptor.length, digest: descriptor.digest) { [self] parsed in
                        self.queue.async { [self] in
                            guard self.validationRevision == revision else { return }
                            guard let parsed, let updates = plan.byPage[position] else { self.finishValidation(false); return }
                            do {
                                var values: [Int?] = []
                                try PanelStickerPageUpdates.forEachPage(indexes: [parsed], updates: updates, dimension: dimension, modelRevision: modelRevision) { try append($0, to: &values) }
                                replacements[position] = values
                                process(offset + 1)
                            } catch { self.finishValidation(false) }
                        }
                    }
                    self.validation.set(ActionDisposable { request.cancel() })
                } catch { self.finishValidation(false) }
            }
            process(0)
        } catch {
            if pendingValidation != nil { finishValidation(false) }
            else { Queue.mainQueue().async { completion(.failure(error)) } }
        }
    }

    private func publishPages(_ prepared: PanelStickerAtomicPages.Prepared, imported: Bool, retainPrevious: Bool, revision: Int, permit: PanelStickerWorkerWritePermit? = nil, pinImport: Bool = true, preservePrevious: (PanelStickerAtomicPages.Snapshot, DocumentStickerPageManifest)? = nil, onError: ((Error) -> Void)? = nil, expectedCollectionRevision: Int? = nil) {
        validatePages(prepared.snapshot, revision: revision) { [self, prepared] result in
            guard let (manifest, catalog) = result else { self.finishValidation(false); return }
            do {
                let newIdentity = try prepared.snapshot.identity()
                if let permit {
                    try permit.commit {
                        try prepared.commit(retainPrevious: retainPrevious, pin: nil, preservePrevious: preservePrevious, beforePublication: {
                            guard expectedCollectionRevision == nil || self.collectionRevision == expectedCollectionRevision else { throw PanelStickerAtomicShardsError.conflict }
                        })
                    }
                } else {
                    try prepared.commit(retainPrevious: retainPrevious, pin: imported && pinImport ? manifest : nil, preservePrevious: preservePrevious)
                }
                self.pageSnapshot = prepared.snapshot
                self.pageIdentity = newIdentity
                self.pageManifest = manifest
                self.loadedPages = catalog
                self.loadedShards = nil
                self.shardSnapshot = nil
                self.loadedIndex = nil
                self.unverifiedIdentity = nil
                self.cacheFailed = false
                self.indexRevision += 1
                self.startCollectionIfNeeded()
                self.index.set(Index(revision: self.indexRevision, contents: [], paged: PagedIndex(snapshot: prepared.snapshot, manifest: manifest)))
                if imported {
                    self.importRevision += 1
                    self.importRevisionValue.set(self.importRevision)
                }
                self.finishValidation(true)
            } catch PanelStickerAtomicShardsError.conflict {
                self.finishValidation(false)
                self.invalidateAndReload()
            } catch let PanelStickerAtomicShardsError.publishedButSyncFailed(code) {
                onError?(PanelStickerAtomicShardsError.publishedButSyncFailed(code))
                self.finishValidation(false)
                self.invalidateAndReload()
            } catch {
                onError?(error)
                self.finishValidation(false)
            }
        }
    }

    func indexSnapshot(completion: @escaping (Result<PanelStickerVersionedIndex, Error>) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            if let readyError = self.indexReadinessError {
                Queue.mainQueue().async { completion(.failure(readyError)) }
                return
            }
            let indexes = self.loadedPages?.pages ?? (self.loadedShards?.compactMap { $0 } ?? self.loadedIndex.map { [$0] } ?? []).map(PanelStickerPageHeader.init)
            let snapshot = PanelStickerVersionedIndex(indexes: indexes, revision: self.indexRevision)
            Queue.mainQueue().async { completion(.success(snapshot)) }
        }
    }

    func loadIndexPage(_ position: Int, expectedRevision: Int, completion: @escaping (Result<DocumentStickerIndex, Error>) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            if let error = self.indexReadinessError {
                Queue.mainQueue().async { completion(.failure(error)) }
                return
            }
            guard self.indexRevision == expectedRevision else {
                Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.conflict)) }
                return
            }
            if let catalog = self.loadedPages, let snapshot = self.pageSnapshot, let manifest = self.pageManifest {
                guard catalog.pages.indices.contains(position), manifest.pages.indices.contains(position) else {
                    Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.invalidIndex)) }
                    return
                }
                do {
                    let file = try snapshot.openPage(position)
                    let descriptor = manifest.pages[position]
                    _ = DocumentClient.shared.parseStickerPage(file: file, length: descriptor.length, digest: descriptor.digest) { [self] page in
                        self.queue.async { [self] in
                            guard self.indexRevision == expectedRevision else { Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.conflict)) }; return }
                            guard let page else { Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.unreadableCache)) }; return }
                            Queue.mainQueue().async { completion(.success(page)) }
                        }
                    }
                } catch { Queue.mainQueue().async { completion(.failure(error)) } }
                return
            }
            let indexes = self.loadedShards?.compactMap { $0 } ?? self.loadedIndex.map { [$0] } ?? []
            guard indexes.indices.contains(position) else {
                Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.invalidIndex)) }
                return
            }
            Queue.mainQueue().async { completion(.success(indexes[position])) }
        }
    }

    func replaceIndex(metadata: Data, vectors: Data, expectedRevision: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            if let readyError = self.indexReadinessError {
                Queue.mainQueue().async { completion(.failure(readyError)) }
                return
            }
            guard self.indexRevision == expectedRevision else {
                Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.conflict)) }
                return
            }
            self.load(metadata: metadata, vectors: vectors, persist: true) { saved in
                completion(saved ? .success(()) : .failure(PanelStickerIndexBuilderError.persistenceFailed))
            }
        }
    }

    func replaceIndexPages(_ scratch: PanelStickerReembeddingScratch, expectedRevision: Int, permit: PanelStickerWorkerWritePermit, completion: @escaping (Result<Void, Error>) -> Void) {
        beginIfNeeded()
        queue.async { [self, scratch] in
            if let readyError = self.indexReadinessError {
                Queue.mainQueue().async { completion(.failure(readyError)) }
                return
            }
            guard self.indexRevision == expectedRevision else {
                Queue.mainQueue().async { completion(.failure(PanelStickerIndexBuilderError.conflict)) }
                return
            }
            do {
                let expected = try self.pageIdentity ?? self.shardSnapshot?.identity() ?? self.unverifiedIdentity
                let prepared = try self.pageStore.prepare(expected: expected) { emit in
                    try withoutActuallyEscaping(emit) { output in
                        try scratch.forEach { try output(.data($0)) }
                    }
                }
                self.beginValidation { saved in completion(saved ? .success(()) : .failure(PanelStickerIndexBuilderError.persistenceFailed)) }
                self.publishPages(prepared, imported: false, retainPrevious: self.pageSnapshot == nil, revision: self.validationRevision, permit: permit)
            } catch {
                Queue.mainQueue().async { completion(.failure(error)) }
            }
        }
    }

    func importedIndexChanges() -> Signal<Int, NoError> {
        importRevisionValue.get()
    }

    func recoveryNames(completion: @escaping (Result<[String], Error>) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            self.recoveryGate.request(completion) { completion in
                self.startRecoveryNames(completion: completion)
            }
        }
    }

    func removableRecoveryNames(completion: @escaping (Result<[String], Error>) -> Void) {
        queue.async { [self] in
            do {
                let names = try self.shardStore.recoveryNames().filter { $0.hasPrefix(".rebuild-") }
                Queue.mainQueue().async { completion(.success(names)) }
            } catch {
                Queue.mainQueue().async { completion(.failure(error)) }
            }
        }
    }

    private func startRecoveryNames(completion: @escaping (Result<[String], Error>) -> Void) {
            guard self.pendingValidation == nil else {
                Queue.mainQueue().async { completion(.failure(PanelStickerAtomicShardsError.busy)) }
                return
            }
            do {
                var names = try self.shardStore.recoveryNames()
                names.insert(contentsOf: ["rebuild-backup", "rebuild-recent", "import-backup"], at: 0)
                var valid: [String] = []
                self.beginValidation { success in
                    completion(success ? .success(valid) : .failure(PanelStickerAtomicShardsError.busy))
                }
                let revision = self.validationRevision
                func check(_ position: Int) {
                    guard self.validationRevision == revision else { return }
                    guard position < names.count else { self.finishValidation(true); return }
                    let name = names[position]
                    let shard: PanelStickerAtomicShards.Snapshot?
                    do {
                        shard = try self.shardStore.openRecovery(name: name)
                    } catch PanelStickerAtomicShardsError.busy {
                        self.finishValidation(false)
                        return
                    } catch {
                        shard = nil
                    }
                    if let snapshot = shard {
                        self.validateSnapshot(snapshot, revision: revision) { result in
                            if result != nil { valid.append(name) }
                            check(position + 1)
                        }
                    } else {
                        do {
                            let snapshot = try self.pageStore.openRecovery(name: name)
                            self.validatePages(snapshot, revision: revision) { result in
                                if result != nil { valid.append(name) }
                                check(position + 1)
                            }
                        } catch PanelStickerAtomicShardsError.busy {
                            self.finishValidation(false)
                        } catch {
                            check(position + 1)
                        }
                    }
                }
                check(0)
            } catch {
                Queue.mainQueue().async { completion(.failure(error)) }
            }
    }

    func restoreRecovery(name: String, completion: @escaping (Bool) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            guard self.cacheReady, self.pendingValidation == nil else {
                Queue.mainQueue().async { completion(false) }
                return
            }
            do {
                let identity = try self.shardStore.currentIdentity()
                let candidate = try self.shardStore.openRecovery(name: name)
                self.beginValidation(completion)
                let revision = self.validationRevision
                self.migrateShards(candidate, expected: identity, imported: true, revision: revision)
            } catch {
                self.restorePageRecovery(name: name, completion: completion)
            }
        }
    }

    func deleteRecovery(name: String, completion: @escaping (Bool) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            guard self.cacheReady, self.pendingValidation == nil else {
                Queue.mainQueue().async { completion(false) }
                return
            }
            let removed: Bool
            do {
                try self.shardStore.deleteRebuildRecovery(name: name)
                removed = true
            } catch {
                removed = false
            }
            Queue.mainQueue().async { completion(removed) }
        }
    }

    private func restorePageRecovery(name: String, completion: @escaping (Bool) -> Void) {
        do {
            let identity = try shardStore.currentIdentity()
            let snapshot = try pageStore.openRecovery(name: name)
            beginValidation(completion)
            let revision = validationRevision
            validatePages(snapshot, revision: revision) { [self] result in
                guard let (manifest, catalog) = result else { self.finishValidation(false); return }
                do {
                    let prepared = try self.pageStore.prepare(expected: identity) { emit in
                        for position in catalog.pages.indices {
                            let file = try snapshot.openPage(position)
                            let size = manifest.pages[position].length
                            let bytes = file.readData(ofLength: size + 1)
                            file.closeFile()
                            guard bytes.count == size else { throw PanelStickerIndexBuilderError.unreadableCache }
                            try emit(.data(bytes))
                        }
                    }
                    self.publishPages(prepared, imported: true, retainPrevious: false, revision: revision, pinImport: false)
                } catch { self.finishValidation(false) }
            }
        } catch {
            Queue.mainQueue().async { completion(false) }
        }
    }

    func rebuild(completion: @escaping (PanelStickerRebuildResult) -> Void) {
        beginIfNeeded()
        queue.async { [self] in
            guard self.cacheReady, !self.cacheFailed, self.pendingValidation == nil else {
                Queue.mainQueue().async { completion(.failure) }
                return
            }
            do {
                let expected = try self.shardStore.currentIdentity()
                let previous: (PanelStickerAtomicPages.Snapshot, DocumentStickerPageManifest)?
                if let snapshot = self.pageSnapshot, let manifest = self.pageManifest {
                    previous = (snapshot, manifest)
                } else {
                    guard expected == nil else { throw PanelStickerAtomicShardsError.invalid }
                    previous = nil
                }
                let prepared = try self.pageStore.prepareEmpty(expected: expected)
                let backupLimit = Atomic(value: false)
                self.beginValidation { success in
                    completion(success ? .success : (backupLimit.with { $0 } ? .backupLimit : .failure))
                }
                self.publishPages(prepared, imported: true, retainPrevious: false, revision: self.validationRevision, pinImport: false, preservePrevious: previous, onError: { error in
                    if let error = error as? PanelStickerAtomicShardsError, case .rebuildBackupLimit = error { _ = backupLimit.swap(true) }
                })
            } catch {
                Queue.mainQueue().async { completion(.failure) }
            }
        }
    }

    func stickerCollection() -> Signal<PanelStickerCollectionSnapshot?, NoError> {
        beginIfNeeded()
        queue.async { [self] in startCollectionIfNeeded() }
        return files.get() |> map { collection in
            guard collection.revision > 0 else { return nil }
            return PanelStickerCollectionSnapshot(files: collection.order.compactMap { collection.files[$0]?._parse() }, mayBeTruncated: collection.mayBeTruncated)
        }
    }

    func stickerFrame(_ file: TelegramMediaFile) -> Signal<CGImage?, NoError> {
        PanelStickerFrameRenderer.image(postbox: account.postbox, file: file)
    }

    var frameExportProgress: Signal<PanelStickerFrameExportState, NoError> { frameExporter.progress }

    func cancelFrameExport() { frameExporter.cancel() }

    func exportFrames(to root: URL, completion: @escaping (Bool, PanelStickerFrameExportState, URL) -> Void) {
        let directory = root.appendingPathComponent("StickerSemanticIndexExport", isDirectory: true).appendingPathComponent("\(account.id.int64)", isDirectory: true)
        frameExporter.start(directory: directory, collection: stickerCollection(), renderFrame: { [self] file in
            self.stickerFrame(file)
        }, completion: { success, state in
            completion(success, state, state.directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? directory)
        })
    }

    func indexWorker(language: String) -> PanelStickerIndexWorker {
        var result: PanelStickerIndexWorker?
        queue.sync {
            if let worker {
                result = worker
            } else {
                let path = URL(fileURLWithPath: account.basePath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
                let pathHash = path.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
                let identifier = "org.telegram.sticker-index.\(account.id.int64).\(String(pathHash, radix: 16))"
                let created = PanelStickerIndexWorker(search: self, language: language, activityIdentifier: identifier)
                worker = created
                result = created
            }
        }
        return result!
    }

    private var indexReadinessError: PanelStickerIndexBuilderError? {
        if !cacheReady { return .notReady }
        if cacheFailed { return .unreadableCache }
        if pendingValidation != nil { return .busy }
        return nil
    }

    private func rank(_ query: String, tokens: [String], script: StickerScript, language: String, primary: Bool, collection: Collection, index: Index, premiumIsBlocked: Bool) -> Signal<PanelStickerSearchOutcome, NoError> {
        if let paged = index.paged {
            return rankPages(query, tokens: tokens, script: script, language: language, primary: primary, collection: collection, index: index, paged: paged, premiumIsBlocked: premiumIsBlocked)
        }
        return Signal { [weak self] subscriber in
            guard let self else { subscriber.putCompletion(); return EmptyDisposable }
            let cancelled = Atomic(value: false)
            self.queue.justDispatchWithQoS(qos: .userInitiated) { [weak self] in
                guard let self, !cancelled.with({ $0 }) else { return }
                let queryVector = PanelStickerRankSafety.vector(self.embedder.embed(query, script: script))
                let withVectors = queryVector != nil && index.contents.first.map { $0.dimension == self.embedder.dimension && $0.modelRevision == self.embedder.modelRevision } == true
                let key = CandidateKey(collection: collection.revision, index: index.revision, script: script, language: language, usePrimary: primary, withVectors: withVectors, premiumIsBlocked: premiumIsBlocked)
                var results: [StickerRankResult] = []
                for page in index.contents {
                    guard !cancelled.with({ $0 }) else { return }
                    let candidates = self.candidates(collection: collection, index: page, key: key)
                    let rankedPage = StickerRanker.rank(queryVector: withVectors ? queryVector : nil, queryTokens: tokens, candidates: candidates, threshold: 0.35, limit: 60).filter { $0.score.isFinite }
                    PanelStickerRankMerge.append(rankedPage, to: &results, limit: 60)
                }
                let ranked = results
                    .compactMap { result in
                        let id = MediaId(namespace: result.fileId.namespace, id: result.fileId.id)
                        return collection.files[id]?._parse()
                    }
                guard !cancelled.with({ $0 }) else { return }
                subscriber.putNext(PanelStickerSearchOutcome(files: ranked, failed: false, truncated: collection.mayBeTruncated))
                subscriber.putCompletion()
            }
            return ActionDisposable { _ = cancelled.swap(true) }
        }
    }

    private func rankPages(_ query: String, tokens: [String], script: StickerScript, language: String, primary: Bool, collection: Collection, index: Index, paged: PagedIndex, premiumIsBlocked: Bool) -> Signal<PanelStickerSearchOutcome, NoError> {
        Signal { [weak self] subscriber in
            guard let self else { subscriber.putCompletion(); return EmptyDisposable }
            let cancelled = Atomic(value: false)
            let disposable = MetaDisposable()
            self.queue.justDispatchWithQoS(qos: .userInitiated) { [weak self] in
                guard let self, !cancelled.with({ $0 }) else { return }
                let queryVector = PanelStickerRankSafety.vector(self.embedder.embed(query, script: script))
                var results: [StickerRankResult] = []
                func process(_ position: Int) {
                    guard !cancelled.with({ $0 }) else { return }
                    if position == paged.manifest.pages.count {
                        subscriber.putNext(PanelStickerSearchOutcome(files: results.compactMap { collection.files[MediaId(namespace: $0.fileId.namespace, id: $0.fileId.id)]?._parse() }, failed: false, truncated: collection.mayBeTruncated))
                        subscriber.putCompletion()
                        return
                    }
                    do {
                        let file = try paged.snapshot.openPage(position)
                        let descriptor = paged.manifest.pages[position]
                        let request = DocumentClient.shared.parseStickerPage(file: file, length: descriptor.length, digest: descriptor.digest) { [weak self] page in
                            self?.queue.async { [weak self] in
                                guard let self, !cancelled.with({ $0 }) else { return }
                                guard let page else { subscriber.putNext(PanelStickerSearchOutcome(files: [], failed: true, truncated: collection.mayBeTruncated)); subscriber.putCompletion(); return }
                                let withVectors = queryVector != nil && Int(page.dimension) == self.embedder.dimension && Int(page.modelRevision) == self.embedder.modelRevision
                                let key = CandidateKey(collection: collection.revision, index: index.revision, script: script, language: language, usePrimary: primary, withVectors: withVectors, premiumIsBlocked: premiumIsBlocked)
                                let candidates = self.candidates(collection: collection, index: page, key: key)
                                let ranked = StickerRanker.rank(queryVector: withVectors ? queryVector : nil, queryTokens: tokens, candidates: candidates, threshold: 0.35, limit: 60).filter { $0.score.isFinite }
                                PanelStickerRankMerge.append(ranked, to: &results, limit: 60)
                                process(position + 1)
                            }
                        }
                        disposable.set(ActionDisposable { request.cancel() })
                    } catch { subscriber.putNext(PanelStickerSearchOutcome(files: [], failed: true, truncated: collection.mayBeTruncated)); subscriber.putCompletion() }
                }
                process(0)
            }
            return ActionDisposable { _ = cancelled.swap(true); disposable.dispose() }
        }
    }

    private func candidates(collection: Collection, index: DocumentStickerIndex, key: CandidateKey) -> [StickerRankCandidate] {
        return index.records.compactMap { record in
            guard record.revision == StickerIndexRevision.current else { return nil }
            let id = MediaId(namespace: record.fileId.namespace, id: record.fileId.id)
            guard let sticker = collection.files[id], !key.premiumIsBlocked || !sticker.isPremiumSticker else { return nil }
            let relation = PanelStickerLanguagePolicy.relation(stored: record.primaryLanguage, current: key.language)
            let selected = PanelStickerSearchTerms.select(record: record, script: key.script, usePrimary: key.usePrimary, relation: relation)
            let rankId = StickerRankFileId(namespace: id.namespace, id: id.id)
            return StickerRankCandidate(fileId: rankId, vector: key.withVectors ? PanelStickerRankSafety.vector(Self.vector(in: index, row: selected.row)) : nil, tags: selected.terms)
        }
    }

    private var cacheURL: URL {
        URL(fileURLWithPath: account.basePath, isDirectory: true).appendingPathComponent("sticker-semantic-index", isDirectory: false)
    }

    private var shardStore: PanelStickerAtomicShards {
        PanelStickerAtomicShards(root: URL(fileURLWithPath: account.basePath, isDirectory: true).appendingPathComponent("sticker-semantic-index-shards", isDirectory: true))
    }

    private var pageStore: PanelStickerAtomicPages {
        PanelStickerAtomicPages(root: URL(fileURLWithPath: account.basePath, isDirectory: true).appendingPathComponent("sticker-semantic-index-shards", isDirectory: true))
    }

    private func beginIfNeeded() {
        queue.async { [self] in
            guard !self.started else { return }
            self.started = true
            self.loadInitialCache()
            self.monitorExternalGeneration()
        }
    }

    private func loadInitialCache() {
        do {
            if let snapshot = try shardStore.open() {
                loadExistingShards(snapshot)
                return
            }
            if loadedShards != nil || loadedPages != nil {
                shardSnapshot = nil
                loadedShards = nil
                pageSnapshot = nil
                pageIdentity = nil
                pageManifest = nil
                loadedPages = nil
                index.set(nil)
                cacheFailed = true
                finishCacheLoading()
                return
            }
        } catch PanelStickerAtomicShardsError.busy {
            queue.after(2) { [weak self] in self?.loadInitialCache() }
            return
        } catch {
            do {
                let snapshot = try pageStore.open()
                loadExistingPages(snapshot, identity: try snapshot.identity())
            } catch {
                unverifiedIdentity = try? shardStore.currentIdentity()
                cacheFailed = true
                finishCacheLoading()
            }
            return
        }
        do {
            var info = stat()
            if lstat(cacheURL.path, &info) != 0 {
                cacheFailed = errno != ENOENT
                finishCacheLoading()
                return
            }
            guard let file = Self.openInput(cacheURL) else {
                cacheFailed = true
                finishCacheLoading()
                return
            }
            loadImport(metadata: file, vectors: nil, imported: false) { [weak self] loaded in
                self?.queue.async { [weak self] in
                    guard let self else { return }
                    self.cacheFailed = !loaded && self.loadedIndex == nil
                    self.finishCacheLoading()
                }
            }
        }
    }

    private func loadExistingPages(_ snapshot: PanelStickerAtomicPages.Snapshot, identity: PanelStickerAtomicShards.Identity?) {
        validationRevision += 1
        let revision = validationRevision
        pendingValidation = { [weak self] loaded in
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.cacheFailed = !loaded
                self.finishCacheLoading()
            }
        }
        validatePages(snapshot, revision: revision) { [self] result in
            guard let (manifest, catalog) = result else {
                self.unverifiedIdentity = identity
                self.finishValidation(false)
                return
            }
            self.pageSnapshot = snapshot
            self.pageIdentity = identity
            self.pageManifest = manifest
            self.loadedPages = catalog
            self.loadedShards = nil
            self.shardSnapshot = nil
            self.loadedIndex = nil
            self.unverifiedIdentity = nil
            self.indexRevision += 1
            self.startCollectionIfNeeded()
            self.index.set(Index(revision: self.indexRevision, contents: [], paged: PagedIndex(snapshot: snapshot, manifest: manifest)))
            self.finishValidation(true)
        }
    }

    private func validatePages(_ snapshot: PanelStickerAtomicPages.Snapshot, revision: Int, completion: @escaping ((DocumentStickerPageManifest, PanelStickerPageCatalog)?) -> Void) {
        let request = DocumentClient.shared.parseStickerPageManifest(snapshot.manifest) { [self] manifest in
            self.queue.async { [self] in
                guard self.validationRevision == revision else { return }
                guard let manifest else { completion(nil); return }
                let state = PageValidationState()
                func validate(_ position: Int) {
                    guard self.validationRevision == revision else { return }
                    if position == manifest.pages.count {
                        completion((try? PanelStickerPageCatalog(pages: state.pages)).map { (manifest, $0) })
                        return
                    }
                    func accept(_ parsed: DocumentStickerIndex?) {
                        guard let parsed,
                              state.pages.first.map({ $0.dimension == parsed.dimension && $0.modelRevision == parsed.modelRevision }) ?? true else { completion(nil); return }
                        for record in parsed.records {
                            guard state.ids.insert(record.fileId).inserted, state.ids.count <= DocumentStickerPageLimits.maximumRecords else { completion(nil); return }
                        }
                        state.pages.append(PanelStickerPageHeader(parsed))
                        self.queue.async { validate(position + 1) }
                    }
                    do {
                        let file = try snapshot.openPage(position)
                        let descriptor = manifest.pages[position]
                        let request = DocumentClient.shared.parseStickerPage(file: file, length: descriptor.length, digest: descriptor.digest) { [self] parsed in
                            self.queue.async { [self] in
                                guard self.validationRevision == revision else { return }
                                accept(parsed)
                            }
                        }
                        validation.set(ActionDisposable { request.cancel() })
                    } catch { completion(nil) }
                }
                validate(0)
            }
        }
        validation.set(request.map { cancellation in ActionDisposable { cancellation.cancel() } })
    }

    private func loadExistingShards(_ snapshot: PanelStickerAtomicShards.Snapshot) {
        validationRevision += 1
        let revision = validationRevision
        pendingValidation = { [weak self] loaded in
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.cacheFailed = !loaded
                self.finishCacheLoading()
            }
        }
        do {
            migrateShards(snapshot, expected: try snapshot.identity(), imported: false, revision: revision)
        } catch {
            unverifiedIdentity = try? snapshot.identity()
            finishValidation(false)
        }
    }

    private func migrateShards(_ snapshot: PanelStickerAtomicShards.Snapshot, expected: PanelStickerAtomicShards.Identity?, imported: Bool, revision: Int) {
        do {
            let scratch = try PanelStickerReembeddingScratch()
            let state = PageValidationState()
            func fail() {
                self.unverifiedIdentity = expected
                self.finishValidation(false)
            }
            func migrate(_ position: Int) {
                guard self.validationRevision == revision else { return }
                if position == DocumentStickerShardWire.shardCount {
                    do {
                        _ = try PanelStickerPageCatalog(pages: state.pages)
                        let prepared = try self.pageStore.prepare(expected: expected) { emit in
                            try withoutActuallyEscaping(emit) { output in
                                try scratch.forEach { try output(.data($0)) }
                            }
                        }
                        self.publishPages(prepared, imported: imported, retainPrevious: true, revision: revision, pinImport: false)
                    } catch { fail() }
                    return
                }
                do {
                    let data = try snapshot.readShard(position)
                    let request = DocumentClient.shared.parseStickerShard(manifest: snapshot.manifest, position: position, shard: data) { [self] parsed in
                        self.queue.async { [self] in
                            guard self.validationRevision == revision else { return }
                            guard let parsed else { fail(); return }
                            if let index = parsed.index {
                                let header = PanelStickerPageHeader(index)
                                guard state.pages.first.map({ $0.dimension == header.dimension && $0.modelRevision == header.modelRevision }) ?? true else { fail(); return }
                                for record in header.records {
                                    guard state.ids.insert(record.fileId).inserted, state.ids.count <= DocumentStickerPageLimits.maximumRecords else { fail(); return }
                                }
                                do {
                                    try PanelStickerPagePartition.forEachPage(index) { try scratch.append($0) }
                                    state.pages.append(header)
                                } catch { fail(); return }
                            }
                            migrate(position + 1)
                        }
                    }
                    self.validation.set(request.map { cancellation in ActionDisposable { cancellation.cancel() } })
                } catch { fail() }
            }
            migrate(0)
        } catch {
            unverifiedIdentity = expected
            finishValidation(false)
        }
    }

    private func validateSnapshot(_ snapshot: PanelStickerAtomicShards.Snapshot, revision: Int, completion: @escaping ([DocumentStickerIndex?]?) -> Void) {
        func validate(_ position: Int, _ shards: [DocumentStickerIndex?]) {
            guard self.validationRevision == revision else { return }
            if position == DocumentStickerShardWire.shardCount {
                completion(DocumentStickerShardIndex(shards: shards).isValid ? shards : nil)
                return
            }
            do {
                let shard = try snapshot.readShard(position)
                let request = DocumentClient.shared.parseStickerShard(manifest: snapshot.manifest, position: position, shard: shard) { [self] parsed in
                    self.queue.async { [self] in
                        guard self.validationRevision == revision else { return }
                        guard let parsed else {
                            completion(nil)
                            return
                        }
                        var next = shards
                        next[position] = parsed.index
                        validate(position + 1, next)
                    }
                }
                validation.set(request.map { cancellation in ActionDisposable { cancellation.cancel() } })
            } catch {
                completion(nil)
            }
        }
        validate(0, Array(repeating: nil, count: DocumentStickerShardWire.shardCount))
    }

    private func monitorExternalGeneration() {
        queue.after(2) { [weak self] in
            guard let self, self.started else { return }
            if self.cacheReady && self.pendingValidation == nil {
                do {
                    let changed = try self.cacheFailed && self.unverifiedIdentity != nil
                        ? self.shardStore.hasChanged(sinceIdentity: self.unverifiedIdentity)
                        : self.pageIdentity != nil
                            ? self.shardStore.hasChanged(sinceIdentity: self.pageIdentity)
                            : self.shardStore.hasChanged(since: self.shardSnapshot)
                    if changed {
                        self.invalidateAndReload()
                    }
                } catch PanelStickerAtomicShardsError.busy {
                } catch {
                    self.cacheFailed = true
                }
            }
            self.monitorExternalGeneration()
        }
    }

    private func invalidateAndReload() {
        cacheReady = false
        recoveryGate.beginLoading()
        indexRevision += 1
        importRevision += 1
        importRevisionValue.set(importRevision)
        loadInitialCache()
    }

    private func finishCacheLoading() {
        cacheReady = true
        let imports = deferredImports
        deferredImports.removeAll()
        for item in imports {
            loadImport(metadata: item.metadata, vectors: item.vectors, imported: true, completion: item.completion)
        }
        let deferredJSONL = self.deferredJSONL
        self.deferredJSONL = nil
        deferredJSONL?()
        recoveryGate.finishLoading { [self] completion in
            startRecoveryNames(completion: completion)
        }
    }

    private func startCollectionIfNeeded() {
        guard !collectionStarted else { return }
        collectionStarted = true
        let recent = Namespaces.OrderedItemList.CloudRecentStickers
        let saved = Namespaces.OrderedItemList.CloudSavedStickers
        let collections = account.postbox.itemCollectionsView(orderedItemListCollectionIds: [saved, recent], namespaces: [Namespaces.ItemCollection.CloudStickerPacks], aroundIndex: nil, count: 12001)
        collection.set((collections |> deliverOn(queue)).start(next: { [weak self] view in
            guard let self else { return }
            self.collectionRevision += 1
            let stickers = Self.stickers(in: view)
            self.files.set(Collection(revision: self.collectionRevision, files: stickers.files, order: stickers.order, mayBeTruncated: view.entries.count >= 12001))
        }))
    }

    private func loadImport(metadata: FileHandle, vectors: FileHandle?, imported: Bool, completion: @escaping (Bool) -> Void) {
        beginValidation(completion)
        let revision = validationRevision
        let request = DocumentClient.shared.parseStickerImport(metadata: metadata, vectors: vectors) { [self] output in
            self.queue.async { [self] in
                guard self.validationRevision == revision else { return }
                guard let output else { self.finishValidation(false); return }
                do {
                    let expected = try self.pageIdentity ?? self.shardSnapshot?.identity() ?? self.unverifiedIdentity
                    let prepared = try self.pageStore.prepare(expected: expected) { emit in
                        for position in output.manifest.pages.indices {
                            guard let page = output.page(position) else { throw PanelStickerIndexBuilderError.unreadableCache }
                            try emit(.data(page))
                        }
                    }
                    self.publishPages(prepared, imported: imported, retainPrevious: self.pageSnapshot == nil, revision: revision)
                } catch { self.finishValidation(false) }
            }
        }
        validation.set(ActionDisposable { request.cancel() })
    }

    private func load(metadata: Data, vectors: Data, persist: Bool, imported: Bool = false, completion: @escaping (Bool) -> Void) {
        beginValidation(completion)
        let revision = validationRevision
        let request = DocumentClient.shared.parseStickerIndex(metadata: metadata, vectors: vectors) { [self] loaded in
            self.queue.async { [self] in
                guard self.validationRevision == revision else { return }
                guard let loaded, !loaded.records.isEmpty else {
                    self.finishValidation(false)
                    return
                }
                if persist {
                    do {
                        let expected = try self.pageIdentity ?? self.shardSnapshot?.identity() ?? self.unverifiedIdentity
                        let prepared = try self.pageStore.prepare(expected: expected) { emit in
                            try withoutActuallyEscaping(emit) { output in
                                try PanelStickerPagePartition.forEachPage(loaded) { try output(.data($0)) }
                            }
                        }
                        self.publishPages(prepared, imported: imported, retainPrevious: self.pageSnapshot == nil, revision: revision)
                    } catch {
                        self.finishValidation(false)
                    }
                    return
                }
                self.startCollectionIfNeeded()
                self.loadedIndex = loaded
                self.pageSnapshot = nil
                self.pageIdentity = nil
                self.pageManifest = nil
                self.loadedPages = nil
                self.cacheFailed = false
                self.indexRevision += 1
                self.index.set(Index(revision: self.indexRevision, contents: [loaded]))
                self.finishValidation(true)
            }
        }
        validation.set(request.map { cancellation in ActionDisposable { cancellation.cancel() } })
    }

    private func beginSaveValidation(_ completion: @escaping (Result<Void, Error>) -> Void) -> (Error) -> Void {
        let uncertain = Atomic(value: false)
        beginValidation { success in
            completion(success ? .success(()) : .failure(uncertain.with { $0 } ? PanelStickerIndexBuilderError.publicationUncertain : PanelStickerIndexBuilderError.persistenceFailed))
        }
        return { error in
            if let error = error as? PanelStickerAtomicShardsError, case .publishedButSyncFailed = error { _ = uncertain.swap(true) }
        }
    }

    private func beginValidation(_ completion: @escaping (Bool) -> Void) {
        if let previous = pendingValidation {
            Queue.mainQueue().async { previous(false) }
        }
        pendingValidation = completion
        validationRevision += 1
    }

    private func validateAndPublish(changes: [Int: Data], base: [DocumentStickerIndex?], expected: PanelStickerAtomicShards.Snapshot?, imported: Bool, revision: Int) {
        let positions = changes.keys.sorted()
        func validate(_ offset: Int, _ shards: [DocumentStickerIndex?]) {
            guard self.validationRevision == revision else { return }
            if offset == positions.count {
                guard DocumentStickerShardIndex(shards: shards).isValid else { self.finishValidation(false); return }
                do {
                    let replacing = imported && expected == nil ? self.unverifiedIdentity : nil
                    let snapshot = try self.shardStore.publish(changes: changes, expected: expected, replacingCorrupt: replacing)
                    self.shardSnapshot = snapshot
                    self.pageSnapshot = nil
                    self.pageIdentity = nil
                    self.pageManifest = nil
                    self.loadedPages = nil
                    self.loadedShards = shards
                    self.loadedIndex = nil
                    self.cacheFailed = false
                    self.unverifiedIdentity = nil
                    self.indexRevision += 1
                    self.startCollectionIfNeeded()
                    self.index.set(Index(revision: self.indexRevision, contents: shards.compactMap { $0 }))
                    if imported {
                        self.importRevision += 1
                        self.importRevisionValue.set(self.importRevision)
                    }
                    self.finishValidation(true)
                } catch PanelStickerAtomicShardsError.conflict {
                    self.finishValidation(false)
                    self.invalidateAndReload()
                } catch PanelStickerAtomicShardsError.publishedButSyncFailed {
                    self.finishValidation(false)
                    self.invalidateAndReload()
                } catch {
                    self.finishValidation(false)
                }
                return
            }
            let position = positions[offset]
            guard let data = changes[position] else { self.finishValidation(false); return }
            if data.isEmpty {
                var next = shards
                next[position] = nil
                validate(offset + 1, next)
                return
            }
            guard let parts = DocumentStickerIndexWire.parts(data) else { self.finishValidation(false); return }
            let request = DocumentClient.shared.parseStickerIndex(metadata: parts.metadata, vectors: parts.vectors) { [self] loaded in
                self.queue.async { [self] in
                    guard self.validationRevision == revision else { return }
                    guard let loaded else { self.finishValidation(false); return }
                    var next = shards
                    next[position] = loaded
                    validate(offset + 1, next)
                }
            }
            validation.set(request.map { cancellation in ActionDisposable { cancellation.cancel() } })
        }
        validate(0, base)
    }

    private func finishValidation(_ success: Bool) {
        guard let completion = pendingValidation else { return }
        pendingValidation = nil
        Queue.mainQueue().async { completion(success) }
    }

    private static func read(_ url: URL, limit: Int) -> Data? {
        guard limit >= 0, let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= limit,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { file.closeFile() }
        let data = file.readData(ofLength: size + 1)
        return data.count == size ? data : nil
    }

    private static func openInput(_ url: URL) -> FileHandle? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { close(descriptor); return nil }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func stickers(in view: ItemCollectionsView) -> (files: [MediaId: TelegramMediaFile.Accessor], order: [MediaId]) {
        var files: [MediaId: TelegramMediaFile.Accessor] = [:]
        var order: [MediaId] = []
        func add(_ file: TelegramMediaFile.Accessor) {
            if files[file.fileId] == nil { order.append(file.fileId) }
            files[file.fileId] = file
        }
        for list in view.orderedItemListsViews {
            for item in list.items {
                if let saved = item.contents.get(SavedStickerItem.self) {
                    add(saved.file)
                } else if let recent = item.contents.get(RecentMediaItem.self) {
                    add(recent.media)
                }
            }
        }
        for entry in view.entries {
            if let item = entry.item as? StickerPackItem { add(item.file) }
        }
        return (files, order)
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
