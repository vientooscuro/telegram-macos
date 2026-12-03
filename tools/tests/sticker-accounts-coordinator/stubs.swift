import Foundation
import SwiftSignalKit

public final class Account {
    struct Id { let int64: Int64 }
    let id: Id
    init(_ id: Int64) { self.id = Id(int64: id) }
}

enum FastSettings {
    static let smartStickerSearchDidChange = Notification.Name("test.smartStickerSearchDidChange")
    static var smartStickerSearch = false
}

enum PanelStickerDescriptionAvailability: Equatable { case unavailable }
enum PanelStickerIndexPauseReason: Equatable { case backgroundActivity, thermal, lowPower, externalPower, quota, cacheBusy, tooManyStickers, incompatibleModel, languageMismatch, unreadableCache, persistence }
enum PanelStickerIndexWorkerState: Equatable { case disabled, loading, unavailable(PanelStickerDescriptionAvailability), paused(PanelStickerIndexPauseReason), indexing(done: Int, total: Int), failed(skipped: Int), ready }

final class PanelStickerIndexWorker {
    let value = ValuePromise<PanelStickerIndexWorkerState>(.disabled, ignoreRepeated: true)
    var enabled = false
    var foreground = false
    var language = ""
    var state: Signal<PanelStickerIndexWorkerState, NoError> { value.get() }
    func setEnabled(_ value: Bool) { enabled = value; self.value.set(value ? .ready : .disabled) }
    func setForegroundEligible(_ value: Bool) { foreground = value }
    func setLanguage(_ value: String) { language = value }
}

final class PanelStickerSemanticSearch {
    static var entries: [ObjectIdentifier: PanelStickerSemanticSearch] = [:]
    static var conflict = false
    let worker = PanelStickerIndexWorker()
    static func shared(account: Account) -> PanelStickerSemanticSearch? {
        guard !conflict else { return nil }
        let id = ObjectIdentifier(account)
        if let owner = entries[id] { return owner }
        let owner = PanelStickerSemanticSearch()
        entries[id] = owner
        return owner
    }
    func indexWorker(language: String) -> PanelStickerIndexWorker { worker }
}
