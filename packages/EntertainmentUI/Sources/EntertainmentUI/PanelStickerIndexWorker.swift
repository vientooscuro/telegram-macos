import AppKit
import PlatformServices
import DocumentXPC
import Foundation
import Postbox
import StickerSemanticIndex
import SwiftSignalKit
import TelegramCore

enum PanelStickerIndexPauseReason: Equatable {
    case backgroundActivity
    case thermal
    case lowPower
    case externalPower
    case quota
    case cacheBusy
    case tooManyStickers
    case incompatibleModel
    case languageMismatch
    case unreadableCache
    case persistence
}

enum PanelStickerIndexWorkerState: Equatable {
    case disabled
    case loading
    case unavailable(PanelStickerDescriptionAvailability)
    case paused(PanelStickerIndexPauseReason)
    case indexing(done: Int, total: Int)
    case failed(skipped: Int)
    case ready
}

final class PanelStickerIndexWorker {
    private let queue = Queue(name: "PanelStickerIndexWorker", qos: .utility)
    private weak var search: PanelStickerSemanticSearch?
    private var language: String
    private let activityIdentifier: String
    private let provider: any PanelStickerDescriptionProvider
    private let embedder: any StickerTextEmbedder
    private let externalPower: () -> Bool
    private let powerPollInterval: TimeInterval
    private let processingGate: PanelStickerProcessingGate
    private let collection = MetaDisposable()
    private let imports = MetaDisposable()
    private let render = MetaDisposable()
    private let gateRequest = MetaDisposable()
    private let stateValue = ValuePromise<PanelStickerIndexWorkerState>(.disabled, ignoreRepeated: true)
    private var appObservers: [NSObjectProtocol] = []
    private var activity: NSBackgroundActivityScheduler?
    private var activityCompletion: ((NSBackgroundActivityScheduler.Result) -> Void)?
    private var enabled = false
    private var appActive = false
    private var foregroundEligible = false
    private var foregroundBudget = 0
    private var quotaUntil: TimeInterval = 0
    private var generation = 0
    private var lastImportRevision = 0
    private var indexRevision = 0
    private var currentIndexes: [PanelStickerPageHeader] = []
    private var migration: PanelStickerIndexReembedding?
    private var migrationRevision = 0
    private var activityGeneration = 0
    private var powerMonitorGeneration = 0
    private var lastExternalPower = false
    private var files: [MediaId: TelegramMediaFile] = [:]
    private var order: [MediaId] = []
    private var indexed = Set<MediaId>()
    private var work = PanelStickerIndexWorkQueue<MediaId>()
    private var isRunning = false
    private var isWriting = false
    private var isWaitingForGate = false
    private var processingLease: PanelStickerProcessingGate.Lease?
    private var isRefreshing = false
    private var hasCollection = false
    private var collectionMayBeTruncated = false
    private var pending: [PanelStickerIndexUpdate] = []
    private var pendingDimension = 0
    private var pendingModelRevision = 0
    private var descriptionCancellation: (() -> Void)?
    private var writePermit: PanelStickerWorkerWritePermit?

    init(search: PanelStickerSemanticSearch, language: String, activityIdentifier: String, provider: any PanelStickerDescriptionProvider = PanelStickerDescriptionProviderFactory.make(), embedder: any StickerTextEmbedder = StickerTextEmbedderFactory.make(), externalPower: @escaping () -> Bool = PanelStickerPowerSource.hasExternalPower, powerPollInterval: TimeInterval = 10, processingGate: PanelStickerProcessingGate = .shared) {
        self.search = search
        self.language = language
        self.activityIdentifier = activityIdentifier
        self.provider = provider
        self.embedder = embedder
        self.externalPower = externalPower
        self.powerPollInterval = max(0.1, powerPollInterval)
        self.processingGate = processingGate
    }

    deinit {
        writePermit?.cancel()
        collection.dispose()
        imports.dispose()
        render.dispose()
        gateRequest.dispose()
        processingLease?.release()
        descriptionCancellation?()
        activity?.invalidate()
        activityCompletion?(.deferred)
        for observer in appObservers { NotificationCenter.default.removeObserver(observer) }
    }

    var state: Signal<PanelStickerIndexWorkerState, NoError> { stateValue.get() }

    func setEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.enabled != enabled else { return }
            self.enabled = enabled
            self.generation += 1
            if enabled {
                self.start()
            } else {
                self.stop()
            }
        }
    }

    func setForegroundEligible(_ eligible: Bool) {
        queue.async { [weak self] in
            guard let self, self.foregroundEligible != eligible else { return }
            self.foregroundEligible = eligible
            if self.isWaitingForGate {
                self.generation += 1
                self.gateRequest.set(nil)
                self.isWaitingForGate = false
                self.isRunning = false
                self.isRefreshing = false
            }
            if eligible {
                if self.appActive { self.foregroundBudget = 10 }
                self.pump()
            } else {
                self.cancelForegroundWorkIfNeeded()
                self.pump()
            }
        }
    }

    func setLanguage(_ language: String) {
        queue.async { [weak self] in
            guard let self, self.language != language else { return }
            self.language = language
            if self.enabled && !self.isRunning && !self.isRefreshing { self.pump() }
        }
    }

    private func start() {
        guard let search else { stateValue.set(.disabled); return }
        stateValue.set(.loading)
        search.setAutomaticJSONLEnabled(true)
        imports.set((search.importedIndexChanges() |> deliverOn(queue)).start(next: { [weak self] revision in
            guard let self, self.enabled, revision != self.lastImportRevision else { return }
            self.lastImportRevision = revision
            self.generation += 1
            self.writePermit?.cancel()
            self.writePermit = nil
            self.render.set(nil)
            self.gateRequest.set(nil)
            self.isWaitingForGate = false
            self.processingLease?.release()
            self.processingLease = nil
            self.descriptionCancellation?()
            self.descriptionCancellation = nil
            self.isRunning = false
            self.isWriting = false
            self.isRefreshing = false
            self.pending.removeAll()
            self.migration = nil
            self.currentIndexes = []
            self.indexed.removeAll()
            self.work = PanelStickerIndexWorkQueue()
            self.refreshIndex()
        }))
        collection.set((search.stickerCollection() |> deliverOn(queue)).start(next: { [weak self] snapshot in
            guard let self, self.enabled, let snapshot else { return }
            let files = snapshot.files
            self.hasCollection = true
            self.collectionMayBeTruncated = snapshot.mayBeTruncated
            self.order = files.map(\.fileId)
            self.files = Dictionary(files.map { ($0.fileId, $0) }, uniquingKeysWith: { _, last in last })
            self.refreshIndex()
        }))
        scheduleActivity(interval: 600)
        powerMonitorGeneration += 1
        lastExternalPower = externalPower()
        monitorPower(generation: powerMonitorGeneration)
        let startGeneration = powerMonitorGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.setAppActive(Platform.current.application.isActive)
            let center = NotificationCenter.default
            let active = center.addObserver(forName: Platform.current.application.notification(.didBecomeActive), object: nil, queue: .main) { [weak self] _ in self?.setAppActive(true) }
            let inactive = center.addObserver(forName: Platform.current.application.notification(.didResignActive), object: nil, queue: .main) { [weak self] _ in self?.setAppActive(false) }
            self.queue.async { [weak self] in
                guard let self, self.enabled, self.powerMonitorGeneration == startGeneration else {
                    center.removeObserver(active)
                    center.removeObserver(inactive)
                    return
                }
                self.appObservers.append(contentsOf: [active, inactive])
            }
        }
    }

    private func scheduleActivity(interval: TimeInterval) {
        activity?.invalidate()
        let scheduler = NSBackgroundActivityScheduler(identifier: activityIdentifier)
        scheduler.repeats = true
        scheduler.interval = interval
        scheduler.tolerance = interval / 2
        scheduler.schedule { [weak self] completion in
            guard let self else { completion(.deferred); return }
            self.queue.async { [weak self] in
                guard let self, self.enabled else { completion(.deferred); return }
                guard self.activityCompletion == nil else { completion(.deferred); return }
                self.activityCompletion = completion
                self.activityGeneration += 1
                let activityGeneration = self.activityGeneration
                self.queue.after(300) { [weak self] in
                    guard let self, self.activityGeneration == activityGeneration, self.activityCompletion != nil else { return }
                    self.finishActivity(.deferred)
                    if self.isRunning && !self.isWriting {
                        self.generation += 1
                        self.render.set(nil)
                        self.gateRequest.set(nil)
                        self.isWaitingForGate = false
                        self.processingLease?.release()
                        self.processingLease = nil
                        self.descriptionCancellation?()
                        self.descriptionCancellation = nil
                        self.isRunning = false
                        self.isRefreshing = false
                    }
                    if !self.isWriting && !self.pending.isEmpty { self.flush() }
                }
                self.pump()
            }
        }
        activity = scheduler
    }

    private func monitorPower(generation: Int) {
        queue.after(powerPollInterval) { [weak self] in
            guard let self, self.enabled, self.powerMonitorGeneration == generation else { return }
            let external = self.externalPower()
            if external != self.lastExternalPower {
                self.lastExternalPower = external
                if external, self.activityCompletion == nil {
                    self.scheduleActivity(interval: 1)
                } else if !external, self.activityCompletion != nil {
                    if self.isRunning && !self.isWriting {
                        self.generation += 1
                        self.render.set(nil)
                        self.gateRequest.set(nil)
                        self.isWaitingForGate = false
                        self.processingLease?.release()
                        self.processingLease = nil
                        self.descriptionCancellation?()
                        self.descriptionCancellation = nil
                        self.isRunning = false
                        self.isRefreshing = false
                    }
                    if !self.isWriting { self.flushBeforePause(.externalPower) }
                }
            }
            self.monitorPower(generation: generation)
        }
    }

    private func stop() {
        search?.setAutomaticJSONLEnabled(false)
        writePermit?.cancel()
        writePermit = nil
        collection.set(nil)
        imports.set(nil)
        render.set(nil)
        gateRequest.set(nil)
        isWaitingForGate = false
        processingLease?.release()
        processingLease = nil
        descriptionCancellation?()
        descriptionCancellation = nil
        activity?.invalidate()
        activity = nil
        powerMonitorGeneration += 1
        finishActivity(.deferred)
        for observer in appObservers { NotificationCenter.default.removeObserver(observer) }
        appObservers.removeAll()
        files.removeAll()
        order.removeAll()
        indexed.removeAll()
        work = PanelStickerIndexWorkQueue()
        hasCollection = false
        collectionMayBeTruncated = false
        appActive = false
        foregroundBudget = 0
        quotaUntil = 0
        isRefreshing = false
        isRunning = false
        isWriting = false
        pending.removeAll()
        migration = nil
        currentIndexes = []
        stateValue.set(.disabled)
    }

    private func setAppActive(_ active: Bool) {
        queue.async { [weak self] in
            guard let self, self.enabled, self.appActive != active else { return }
            self.appActive = active
            if active {
                self.foregroundBudget = 10
                self.pump()
            } else {
                self.cancelForegroundWorkIfNeeded()
            }
        }
    }

    private func cancelForegroundWorkIfNeeded() {
        guard activityCompletion == nil, isRunning, !isWriting else { return }
        generation += 1
        render.set(nil)
        gateRequest.set(nil)
        isWaitingForGate = false
        processingLease?.release()
        processingLease = nil
        descriptionCancellation?()
        descriptionCancellation = nil
        isRunning = false
        isRefreshing = false
        flushOrPump()
    }

    private func refreshIndex() {
        guard enabled, hasCollection, !isRefreshing, let search else { return }
        if collectionMayBeTruncated || files.count > 12000 {
            stateValue.set(.paused(.tooManyStickers))
            finishActivity(.deferred)
            return
        }
        isRefreshing = true
        let requestGeneration = generation
        search.indexSnapshot { [weak self] result in
            self?.queue.async { [weak self] in
                guard let self, self.enabled, self.generation == requestGeneration else { return }
                self.isRefreshing = false
                switch result {
                case let .success(snapshot):
                    self.indexRevision = snapshot.revision
                    self.currentIndexes = snapshot.indexes
                    self.indexed = Set(snapshot.indexes.lazy.flatMap(\.records).filter { $0.revision == StickerIndexRevision.current }.map { MediaId(namespace: $0.fileId.namespace, id: $0.fileId.id) })
                    self.indexed.formUnion(self.pending.map { MediaId(namespace: $0.id.namespace, id: $0.id.id) })
                    self.work.update(snapshot: self.order, indexed: self.indexed)
                    self.pump()
                case let .failure(error):
                    self.pause(for: error)
                }
            }
        }
    }

    private func pump() {
        guard enabled, hasCollection, !isRunning, !isRefreshing else { return }
        if collectionMayBeTruncated || files.count > 12000 { stateValue.set(.paused(.tooManyStickers)); finishActivity(.deferred); return }
        if activityCompletion != nil, activity?.shouldDefer == true { flushBeforeDeferral(); return }
        if activityCompletion != nil, !externalPower() { flushBeforePause(.externalPower); return }
        if ProcessInfo.processInfo.systemUptime < quotaUntil { flushBeforePause(.quota); return }
        if #available(macOS 12.0, *), ProcessInfo.processInfo.isLowPowerModeEnabled {
            flushBeforePause(.lowPower)
            return
        }
        if #available(macOS 10.10.3, *), ProcessInfo.processInfo.thermalState == .critical {
            flushBeforePause(.thermal)
            return
        }
        guard case .available = provider.availability else {
            stateValue.set(.unavailable(provider.availability))
            finishActivity(.deferred)
            return
        }
        embedder.prepareAssets()
        guard embedder.dimension > 0, embedder.modelRevision > 0 else {
            stateValue.set(.unavailable(.modelNotReady))
            finishActivity(.deferred)
            queue.after(30) { [weak self] in self?.pump() }
            return
        }
        if migration == nil, let currentIndex = currentIndexes.first,
           Int(currentIndex.dimension) != embedder.dimension || Int(currentIndex.modelRevision) != embedder.modelRevision {
            do {
                migration = try PanelStickerIndexReembedding(indexes: currentIndexes, dimension: embedder.dimension, revision: embedder.modelRevision)
                migrationRevision = indexRevision
            } catch {
                pause(for: error)
                return
            }
        }
        if migration != nil {
            guard activityCompletion != nil else { stateValue.set(.paused(.backgroundActivity)); return }
            acquireForMigration()
            return
        }
        if work.pending.isEmpty {
            if !pending.isEmpty { flush(); return }
            let differentLanguage = currentIndexes.lazy.flatMap(\.records).contains { PanelStickerLanguagePolicy.relation(stored: $0.primaryLanguage, current: language) == .different }
            stateValue.set(!work.skipped.isEmpty ? .failed(skipped: work.skipped.count) : differentLanguage ? .paused(.languageMismatch) : .ready)
            finishActivity(.finished)
            return
        }
        let background = activityCompletion != nil
        let foregroundAllowed: Bool
        if #available(macOS 10.10.3, *) {
            foregroundAllowed = appActive && foregroundEligible && foregroundBudget > 0 && (ProcessInfo.processInfo.thermalState == .nominal || ProcessInfo.processInfo.thermalState == .fair)
        } else {
            foregroundAllowed = appActive && foregroundEligible && foregroundBudget > 0
        }
        guard let id = work.next(isBackground: background, foregroundAllowed: foregroundAllowed), let file = files[id], let search else {
            if !pending.isEmpty { flush(); return }
            stateValue.set(.paused(.backgroundActivity))
            return
        }
        guard #available(macOS 10.15, *) else {
            stateValue.set(.unavailable(.unsupportedSystem))
            finishActivity(.deferred)
            return
        }
        if !background { foregroundBudget -= 1 }
        isRunning = true
        let run = generation
        let done = files.keys.lazy.filter { self.indexed.contains($0) }.count
        stateValue.set(.indexing(done: done, total: done + work.pending.count + work.skipped.count))
        isWaitingForGate = true
        gateRequest.set(processingGate.acquire(primary: foregroundEligible, callbackQueue: queue.queue) { [weak self, weak search] lease in
            guard let self, let search, self.enabled, self.generation == run else { lease.release(); return }
            self.gateRequest.set(nil)
            self.isWaitingForGate = false
            self.processingLease = lease
            self.render.set((search.stickerFrame(file) |> deliverOn(self.queue)).start(next: { [weak self] image in
                guard let self, self.enabled, self.generation == run else { return }
                guard let image else {
                    self.releaseProcessingLease()
                    _ = self.work.renderFailed(id)
                    self.isRunning = false
                    self.queue.after(2) { [weak self] in self?.pump() }
                    return
                }
                self.describe(image: image, id: id, generation: run)
            }))
        })
    }

    @available(macOS 10.15, *)
    private func describe(image: CGImage, id: MediaId, generation: Int) {
        let provider = self.provider
        let language = self.language
        let lease = processingLease
        let callbackQueue = queue
        processingLease = nil
        let task = Task { [weak self] in
            let result: Result<StickerDescription, Error>
            do {
                result = .success(try await provider.describe(image: image, primaryLanguage: language))
            } catch {
                result = .failure(error)
            }
            callbackQueue.async { [weak self] in
                defer { lease?.release() }
                guard let self, self.enabled, self.generation == generation else { return }
                switch result {
                case let .success(description):
                    self.received(description, id: id, language: language, generation: generation)
                case .failure(is CancellationError):
                    self.isRunning = false
                    self.descriptionCancellation = nil
                    self.pump()
                case .failure(PanelStickerDescriptionError.quotaExhausted):
                    self.isRunning = false
                    self.descriptionCancellation = nil
                    self.quotaUntil = ProcessInfo.processInfo.systemUptime + 300
                    self.flushBeforePause(.quota)
                    self.queue.after(300) { [weak self] in self?.pump() }
                case .failure:
                    self.isRunning = false
                    self.descriptionCancellation = nil
                    self.work.finish(id, indexed: false)
                    self.flushOrPump()
                }
            }
        }
        descriptionCancellation = { task.cancel() }
    }

    private func received(_ description: StickerDescription, id: MediaId, language: String, generation: Int) {
        guard enabled, self.generation == generation else { return }
        releaseProcessingLease()
        descriptionCancellation = nil
        let tags = description.tags.joined(separator: " ")
        let primary = StickerScript.detect(in: description.captionPrimary).flatMap { embedder.embed(description.captionPrimary + " " + tags, script: $0) }
        let english = embedder.embed(description.captionEnglish + " " + tags, script: .latin)
        let dimension = embedder.dimension
        let revision = embedder.modelRevision
        guard dimension > 0, revision > 0 else {
            isRunning = false
            embedder.prepareAssets()
            stateValue.set(.unavailable(.modelNotReady))
            finishActivity(.deferred)
            queue.after(30) { [weak self] in self?.pump() }
            return
        }
        if !pending.isEmpty && (pendingDimension != dimension || pendingModelRevision != revision) {
            isRunning = false
            flush()
            return
        }
        if let currentIndex = currentIndexes.first, Int(currentIndex.dimension) != dimension || Int(currentIndex.modelRevision) != revision {
            isRunning = false
            do {
                migration = try PanelStickerIndexReembedding(indexes: currentIndexes, dimension: dimension, revision: revision)
                migrationRevision = indexRevision
                pump()
            } catch {
                pause(for: error)
            }
            return
        }
        pendingDimension = dimension
        pendingModelRevision = revision
        let time = Int32(clamping: Int64(Date().timeIntervalSince1970))
        pending.append(PanelStickerIndexUpdate(id: StickerRankFileId(namespace: id.namespace, id: id.id), description: description, primaryLanguage: language.replacingOccurrences(of: "_", with: "-"), timestamp: time, primary: primary, english: english))
        indexed.insert(id)
        work.finish(id, indexed: true)
        isRunning = false
        flushOrPump()
    }

    private func acquireForMigration() {
        guard enabled, activityCompletion != nil, !isRunning else { return }
        isRunning = true
        isWaitingForGate = true
        let run = generation
        gateRequest.set(processingGate.acquire(primary: foregroundEligible, callbackQueue: queue.queue) { [weak self] lease in
            guard let self, self.enabled, self.generation == run else { lease.release(); return }
            self.gateRequest.set(nil)
            self.isWaitingForGate = false
            self.processingLease = lease
            self.isRunning = false
            self.advanceMigration()
        })
    }

    private func releaseProcessingLease() {
        processingLease?.release()
        processingLease = nil
    }

    private func advanceMigration() {
        defer { releaseProcessingLease() }
        guard enabled, activityCompletion != nil, !isRunning, var migration else { return }
        if let position = migration.needsPage {
            guard let search else { pause(for: PanelStickerIndexBuilderError.persistenceFailed); return }
            isRunning = true
            let run = generation
            search.loadIndexPage(position, expectedRevision: migrationRevision) { [weak self] result in
                self?.queue.async { [weak self] in
                    guard let self, self.enabled, self.generation == run else { return }
                    self.isRunning = false
                    guard var migration = self.migration else { return }
                    do {
                        try migration.load(result.get(), at: position)
                        self.migration = migration
                        self.pump()
                    } catch {
                        self.migration = nil
                        self.pause(for: error)
                    }
                }
            }
            return
        }
        let model = embedder
        do {
            try migration.advance(maximum: 10, modelDimension: { model.dimension }, modelRevision: { model.modelRevision }, embed: { model.embed($0, script: $1) })
            self.migration = migration
            stateValue.set(.indexing(done: migration.completed, total: migration.total))
            guard migration.isComplete else {
                queue.after(0.01) { [weak self] in self?.pump() }
                return
            }
            let snapshot = try migration.snapshot()
            guard let search else { pause(for: PanelStickerIndexBuilderError.persistenceFailed); return }
            isRunning = true
            isWriting = true
            let run = generation
            let permit = PanelStickerWorkerWritePermit()
            writePermit = permit
            search.replaceIndexPages(snapshot, expectedRevision: migrationRevision, permit: permit) { [weak self] result in
                self?.queue.async { [weak self] in
                    guard let self, self.enabled, self.generation == run else { return }
                    self.writePermit = nil
                    self.isRunning = false
                    self.isWriting = false
                    switch result {
                    case .success:
                        self.migration = nil
                        self.refreshIndex()
                    case let .failure(error):
                        self.migration = nil
                        self.pause(for: error)
                    }
                }
            }
        } catch PanelStickerReembeddingError.modelNotReady {
            self.migration = migration
            embedder.prepareAssets()
            stateValue.set(.unavailable(.modelNotReady))
            finishActivity(.deferred)
        } catch {
            self.migration = nil
            pause(for: error)
        }
    }

    private func flushOrPump() {
        if pending.count >= PanelStickerIndexBuilder.maximumBatchSize || work.pending.isEmpty { flush() } else { pump() }
    }

    private func flush() {
        guard enabled, !isRunning else { return }
        guard !pending.isEmpty else { pump(); return }
        guard let search else { stateValue.set(.paused(.persistence)); finishActivity(.deferred); return }
        isRunning = true
        isWriting = true
        let batch = pending
        let run = generation
        let permit = PanelStickerWorkerWritePermit()
        writePermit = permit
        search.saveDescriptions(batch, dimension: pendingDimension, modelRevision: pendingModelRevision, expectedRevision: indexRevision, permit: permit) { [weak self] result in
            self?.queue.async { [weak self] in
                guard let self, self.enabled, self.generation == run else { return }
                self.writePermit = nil
                self.isRunning = false
                self.isWriting = false
                switch result {
                case .success:
                    self.pending.removeFirst(batch.count)
                    self.refreshIndex()
                case let .failure(error):
                    self.pause(for: error)
                }
            }
        }
    }

    private func flushBeforeDeferral() {
        if pending.isEmpty { finishActivity(.deferred); stateValue.set(.paused(.backgroundActivity)) }
        else { flush() }
    }

    private func flushBeforePause(_ reason: PanelStickerIndexPauseReason) {
        if pending.isEmpty { stateValue.set(.paused(reason)); finishActivity(.deferred) }
        else { flush() }
    }

    private func pause(for error: Error) {
        let reason: PanelStickerIndexPauseReason
        switch error {
        case PanelStickerIndexBuilderError.notReady, PanelStickerIndexBuilderError.busy, PanelStickerIndexBuilderError.conflict: reason = .cacheBusy
        case PanelStickerIndexBuilderError.incompatibleModel, PanelStickerReembeddingError.modelChanged: reason = .incompatibleModel
        case PanelStickerIndexBuilderError.unreadableCache, PanelStickerIndexBuilderError.invalidIndex, PanelStickerIndexBuilderError.invalidRecord, PanelStickerReembeddingError.incompleteMetadata: reason = .unreadableCache
        case PanelStickerIndexBuilderError.indexTooLarge: reason = .tooManyStickers
        default: reason = .persistence
        }
        stateValue.set(.paused(reason))
        finishActivity(.deferred)
        if reason == .cacheBusy {
            queue.after(2) { [weak self] in self?.refreshIndex() }
        }
    }

    private func finishActivity(_ result: NSBackgroundActivityScheduler.Result) {
        let completion = activityCompletion
        activityCompletion = nil
        activity?.interval = 600
        activity?.tolerance = 300
        completion?(result)
    }
}
