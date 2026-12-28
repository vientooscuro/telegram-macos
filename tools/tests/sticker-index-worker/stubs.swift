import CoreGraphics
import Foundation
import SwiftSignalKit

struct Platform {
    static let current = Platform()
    var application: Self { self }
    var isActive: Bool { false }
    enum Event: String { case didBecomeActive, didResignActive }
    func notification(_ event: Event) -> Notification.Name { Notification.Name(event.rawValue) }
}

final class NSBackgroundActivityScheduler {
    enum Result { case finished, deferred }
    static let lock = DispatchQueue(label: "test-scheduler")
    static let ready = DispatchSemaphore(value: 0)
    static var latest: NSBackgroundActivityScheduler?
    var repeats = false
    var interval: TimeInterval = 0
    var tolerance: TimeInterval = 0
    var shouldDefer = false
    var block: ((@escaping (Result) -> Void) -> Void)?
    init(identifier: String) { Self.lock.sync { Self.latest = self } }
    func schedule(_ block: @escaping (@escaping (Result) -> Void) -> Void) { self.block = block; Self.ready.signal() }
    func invalidate() { block = nil }
    static func fire(_ completion: @escaping (Result) -> Void) {
        let activity = lock.sync { latest }
        activity?.block?(completion)
    }
}

struct MediaId: Hashable { let namespace: Int32; let id: Int64 }
struct TelegramMediaFile: Equatable { let fileId: MediaId }
struct StickerRankFileId: Hashable { let namespace: Int32; let id: Int64 }
struct StickerDescription { let captionPrimary: String; let captionEnglish: String; let tags: [String]; let hasText: Bool }
enum StickerIndexRevision { static let current: Int32 = 1 }
enum StickerScript { case latin; static func detect(in value: String) -> StickerScript? { .latin } }
protocol StickerTextEmbedder: AnyObject { var dimension: Int { get }; var modelRevision: Int { get }; func embed(_ text: String, script: StickerScript) -> [Float]?; func prepareAssets() }
enum StickerTextEmbedderFactory { static func make() -> any StickerTextEmbedder { FakeEmbedder() } }
final class FakeEmbedder: StickerTextEmbedder { var dimension = 2; var modelRevision = 1; func embed(_ text: String, script: StickerScript) -> [Float]? { [0, 1] }; func prepareAssets() {} }
enum PanelStickerDescriptionAvailability: Equatable { case available; case unsupportedSystem; case modelNotReady }
enum PanelStickerDescriptionError: Error { case quotaExhausted }
enum PanelStickerPowerSource { static func hasExternalPower() -> Bool { true } }
protocol PanelStickerDescriptionProvider { var availability: PanelStickerDescriptionAvailability { get }; func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription }
enum PanelStickerDescriptionProviderFactory { static func make() -> any PanelStickerDescriptionProvider { FakeProvider() } }
struct FakeProvider: PanelStickerDescriptionProvider { var availability: PanelStickerDescriptionAvailability { .available }; func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription { StickerDescription(captionPrimary: "", captionEnglish: "", tags: [], hasText: false) } }
@available(macOS 10.15, *)
final class BlockingProvider: PanelStickerDescriptionProvider {
    let started = DispatchSemaphore(value: 0)
    let continuation = Atomic<CheckedContinuation<Void, Never>?>(value: nil)
    var availability: PanelStickerDescriptionAvailability { .available }
    func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription {
        await withCheckedContinuation { continuation in
            _ = self.continuation.swap(continuation)
            started.signal()
        }
        return StickerDescription(captionPrimary: "", captionEnglish: "", tags: [], hasText: false)
    }
    func finish() { continuation.swap(nil)?.resume() }
}
final class TrackingProvider: PanelStickerDescriptionProvider {
    let started = DispatchSemaphore(value: 0)
    var availability: PanelStickerDescriptionAvailability { .available }
    func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription {
        started.signal()
        return StickerDescription(captionPrimary: "", captionEnglish: "", tags: [], hasText: false)
    }
}
enum PanelStickerIndexBuilderError: Error { case notReady, busy, conflict, incompatibleModel, unreadableCache, invalidIndex, invalidRecord, indexTooLarge, persistenceFailed }
struct PanelStickerIndexUpdate { let id: StickerRankFileId; let description: StickerDescription; let primaryLanguage: String; let timestamp: Int32; let primary: [Float]?; let english: [Float]? }
enum PanelStickerIndexBuilder { static let maximumBatchSize = 10 }
struct FakeRecord { let revision: Int32; let fileId: StickerRankFileId; var primaryLanguage: String? = nil }
struct FakeIndex { let records: [FakeRecord]; let dimension: Int32; let modelRevision: Int32 }
typealias DocumentStickerIndex = FakeIndex
typealias PanelStickerPageHeader = FakeIndex
enum PanelStickerReembeddingError: Error { case modelNotReady, modelChanged, incompleteMetadata }
final class PanelStickerReembeddingScratch {}
struct PanelStickerIndexReembedding {
    var completed = 0; var total = 0; var isComplete = true
    var needsPage: Int? { nil }
    init(indexes: [FakeIndex], dimension: Int, revision: Int) throws {}
    mutating func load(_ index: FakeIndex, at position: Int) throws {}
    mutating func advance(maximum: Int, modelDimension: () -> Int, modelRevision: () -> Int, embed: (String, StickerScript) -> [Float]?) throws {}
    mutating func snapshot() throws -> PanelStickerReembeddingScratch { PanelStickerReembeddingScratch() }
}
struct PanelStickerVersionedIndex { let indexes: [FakeIndex]; let revision: Int }
struct PanelStickerCollectionSnapshot: Equatable { let files: [TelegramMediaFile]; let mayBeTruncated: Bool }
final class PanelStickerSemanticSearch {
    private(set) var automaticJSONLEnabled = false
    func setAutomaticJSONLEnabled(_ enabled: Bool) { automaticJSONLEnabled = enabled }
    let collectionValue: ValuePromise<PanelStickerCollectionSnapshot?>
    let saved = Atomic(value: [PanelStickerIndexUpdate]())
    let imported = ValuePromise<Int>(0, ignoreRepeated: true)
    let importedRecords = Atomic(value: [FakeRecord]())
    let holdFrames = Atomic(value: false)
    let holdWrites = Atomic(value: false)
    let writeRequested = DispatchSemaphore(value: 0)
    let heldWrite = Atomic<(() -> Void)?>(value: nil)
    let frameRequested = DispatchSemaphore(value: 0)
    let framePipe = ValuePipe<CGImage?>()
    let indexDimension = Atomic<Int32>(value: 2)
    let indexModelRevision = Atomic<Int32>(value: 1)
    let revision = Atomic(value: 0)
    let replacements = Atomic(value: 0)
    init() {
        collectionValue = ValuePromise(PanelStickerCollectionSnapshot(files: [TelegramMediaFile(fileId: MediaId(namespace: 1, id: 1)), TelegramMediaFile(fileId: MediaId(namespace: 1, id: 2))], mayBeTruncated: false))
    }
    func stickerCollection() -> Signal<PanelStickerCollectionSnapshot?, NoError> { collectionValue.get() }
    func indexSnapshot(completion: @escaping (Result<PanelStickerVersionedIndex, Error>) -> Void) {
        let records = [FakeRecord(revision: 1, fileId: StickerRankFileId(namespace: 1, id: 1))] + importedRecords.with { $0 } + saved.with { updates in updates.map { FakeRecord(revision: 1, fileId: $0.id, primaryLanguage: $0.primaryLanguage) } }
        completion(.success(PanelStickerVersionedIndex(indexes: [FakeIndex(records: records, dimension: indexDimension.with { $0 }, modelRevision: indexModelRevision.with { $0 })], revision: revision.with { $0 })))
    }
    func importedIndexChanges() -> Signal<Int, NoError> { imported.get() }
    func loadIndexPage(_ position: Int, expectedRevision: Int, completion: @escaping (Result<FakeIndex, Error>) -> Void) {
        indexSnapshot { result in completion(result.map { $0.indexes[position] }) }
    }
    func replaceIndexPages(_ scratch: PanelStickerReembeddingScratch, expectedRevision: Int, permit: PanelStickerWorkerWritePermit, completion: @escaping (Result<Void, Error>) -> Void) {
        guard revision.with({ $0 }) == expectedRevision else { completion(.failure(PanelStickerIndexBuilderError.conflict)); return }
        _ = indexDimension.swap(2)
        _ = indexModelRevision.swap(1)
        _ = replacements.modify { $0 + 1 }
        _ = revision.modify { $0 + 1 }
        completion(.success(()))
    }
    func stickerFrame(_ file: TelegramMediaFile) -> Signal<CGImage?, NoError> {
        if holdFrames.with({ $0 }) {
            frameRequested.signal()
            return framePipe.signal()
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return .single(context?.makeImage())
    }
    func saveDescriptions(_ updates: [PanelStickerIndexUpdate], dimension: Int, modelRevision: Int, expectedRevision: Int, permit: PanelStickerWorkerWritePermit, completion: @escaping (Result<Void, Error>) -> Void) {
        let commit = { [self] in
            do {
                try permit.commit { _ = saved.modify { $0 + updates } }
                completion(.success(()))
            } catch { completion(.failure(error)) }
        }
        if holdWrites.with({ $0 }) {
            _ = heldWrite.swap(commit)
            writeRequested.signal()
        } else { commit() }
    }
}
