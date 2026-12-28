import FeatureNavigation
import Foundation
import FoundationUtils
import InputDataUI
import LoomCore
import LoomTelegram
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

final class PanelStickerSemanticActions {
    private let context: any AccountContextProtocol
    private let semanticSearch = Atomic<PanelStickerSemanticSearch?>(value: nil)

    init(_ context: any AccountContextProtocol) {
        self.context = context
    }

    func bind(_ libraries: LoomLibraries) {
        let session = self
        libraries.bindAction("stickerPanel.importSemanticIndex") { _ in session.importSemanticIndex() }

        libraries.bindAction("stickerPanel.importStickerDescriptions") { _ in session.importStickerDescriptions() }

        libraries.bindAction("stickerPanel.automaticImportStatus") { _ in session.automaticImportStatus() }

        libraries.bindAction("stickerPanel.manualImportStatus") { _ in session.manualImportStatus() }

        func recoveryChoices(_ names: [String]) -> [Value] {
            let root = URL(fileURLWithPath: session.context.account.basePath, isDirectory: true).appendingPathComponent("sticker-semantic-index-shards", isDirectory: true)
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .medium
            let dated = names.map { name in
                let attributes = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path)
                return (name, attributes?[.creationDate] as? Date)
            }.sorted { ($0.1 ?? .distantPast, $0.0) > ($1.1 ?? .distantPast, $1.0) }
            return dated.map { name, date in
                let identifier = date.map { "\(formatter.string(from: $0)) · \(name)" } ?? name
                let title = name == "import-backup" ? "\(L.stickers.semanticRestoreImport) · \(identifier)" : L.stickers.semanticRestoreVersion(identifier)
                return .record(["id": .string(name), "title": .string(title)])
            }
        }
        func listRecovery(_ event: String, _ call: LoomCall, removableOnly: Bool) {
            guard let owner = session.semanticSearchOwner() else {
                LoomAppUI.toast(L.stickers.semanticRestoreFailed, for: session.context.window)
                return
            }
            let deliver: (Result<[String], Error>) -> Void = { result in
                guard case let .success(names) = result else {
                    LoomAppUI.toast(L.stickers.semanticRestoreFailed, for: session.context.window)
                    return
                }
                call.send(event, [.list(recoveryChoices(names))])
            }
            if removableOnly { owner.removableRecoveryNames(completion: deliver) }
            else { owner.recoveryNames(completion: deliver) }
        }
        libraries.bindAction("stickerPanel.semanticRecoveryNames") { (event: String, call: LoomCall) in
            listRecovery(event, call, removableOnly: false)
        }
        libraries.bindAction("stickerPanel.semanticRecoveryDeleteNames") { (event: String, call: LoomCall) in
            listRecovery(event, call, removableOnly: true)
        }

        libraries.bindAction("stickerPanel.restoreSemanticIndex") { (name: String, _: LoomCall) in
            session.restoreSemanticIndex(name)
        }

        libraries.bindAction("stickerPanel.deleteSemanticRecovery") { (name: String, _: LoomCall) in
            session.deleteSemanticRecovery(name)
        }

        libraries.bindAction("stickerPanel.rebuildSemanticIndex") { _ in session.rebuildSemanticIndex() }

        libraries.bindAction("stickerPanel.exportSemanticFrames") { _ in session.exportSemanticFrames() }

        libraries.bindAction("stickerPanel.cancelSemanticExport") { _ in session.semanticSearchOwner()?.cancelFrameExport() }

        libraries.bindSource("stickerPanel.semanticExportProgress") { update in
            guard let owner = session.semanticSearchOwner() else {
                update(.record(["running": .bool(false), "rendered": .int(0), "missing": .int(0), "total": .int(0)]))
                return {}
            }
            let disposable = (owner.frameExportProgress |> deliverOnMainQueue).start(next: { state in
                update(.record(["running": .bool(state.running), "rendered": .int(state.rendered), "missing": .int(state.missing), "total": .int(state.total)]))
            })
            return { disposable.dispose() }
        }
    }

    func importSemanticIndex() {
        let window = context.window
        FeatureFilePanelsHooks.selectFolder(for: window) { [weak self] path in
            guard let self else { return }
            guard let semanticSearch = self.semanticSearchOwner() else {
                LoomAppUI.toast(L.stickers.semanticImportFailed, for: window)
                return
            }
            semanticSearch.importDirectory(URL(fileURLWithPath: path, isDirectory: true)) { imported in
                LoomAppUI.toast(imported ? L.stickers.semanticImported : L.stickers.semanticImportFailed, for: window)
            }
        }
    }

    func importStickerDescriptions() {
        let window = context.window
        let account = context.account
        let context = self.context
        let scope = Self.manualImportScope(account)
        FeatureFilePanelsHooks.filePanel(with: ["jsonl"], allowMultiple: false, for: window) { [weak self] paths in
            guard let self, let path = paths?.first else { return }
            guard PanelStickerManualImportStore.shouldPresent(isCurrentAccount: context.isCurrent, operationCurrent: true) else { return }
            let store = PanelStickerManualImportStore()
            let operation: String
            switch store.begin(scope: scope) {
            case let .started(id): operation = id
            case .busy:
                LoomAppUI.toast(L.stickers.semanticJSONLAutoRunning, for: window)
                return
            case .failed:
                LoomAppUI.toast(L.stickers.semanticJSONLResultSaveFailed, for: window)
                return
            }
            let finish: (PanelStickerManualImportRecord) -> Void = { record in
                let result = store.complete(record, scope: scope, operation: operation)
                guard result != .obsolete,
                      PanelStickerManualImportStore.shouldPresent(isCurrentAccount: context.isCurrent, operationCurrent: store.isCurrent(scope: scope, operation: operation)) else { return }
                LoomAppUI.toast(result == .saved ? Self.manualImportText(record) : L.stickers.semanticJSONLResultSaveFailed, for: window)
            }
            guard let owner = self.semanticSearchOwner() else {
                finish(.init(status: .failed, imported: 0, rejected: 0, unmatched: 0))
                return
            }
            owner.importJSONL(URL(fileURLWithPath: path)) { result in
                let record = PanelStickerManualImportRecord.make(imported: result.imported, rejected: result.rejected, unmatched: result.unmatched, completed: result.completed, truncated: result.collectionTruncated, uncertain: result.publicationUncertain, cancelled: result.cancelled, modelUnavailable: result.modelUnavailable)
                finish(record)
            }
        }
    }

    private static func manualImportScope(_ account: Account) -> String {
        URL(fileURLWithPath: account.basePath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path + "#\(account.id.int64)"
    }

    private static func manualImportText(_ result: PanelStickerManualImportRecord) -> String {
        let text: String
        switch result.status {
        case .running: return L.stickers.semanticJSONLAutoRunning
        case .interrupted: return L.stickers.semanticJSONLAutoInterrupted
        case .truncated: text = L.stickers.semanticJSONLTruncated
        case .uncertain: text = L.stickers.semanticJSONLUncertain("\(result.imported)")
        case .modelUnavailable: text = L.stickers.semanticJSONLModelUnavailable("\(result.imported)")
        case .success: return L.stickers.semanticJSONLImported("\(result.imported)", "\(result.rejected)", "\(result.unmatched)")
        case .partial: text = L.stickers.semanticJSONLPartial("\(result.imported)")
        case .failed: text = L.stickers.semanticJSONLFailed
        }
        return text + L.stickers.semanticJSONLAutoCounts("\(result.imported)", "\(result.rejected)", "\(result.unmatched)")
    }

    func manualImportStatus() {
        let scope = Self.manualImportScope(context.account)
        let store = PanelStickerManualImportStore()
        let text = store.hasWriteFailure(scope: scope) ? L.stickers.semanticJSONLResultSaveFailed : (store.load(scope: scope).map(Self.manualImportText) ?? L.stickers.semanticJSONLResultEmpty)
        LoomAppUI.toast(text, for: context.window)
    }

    func automaticImportStatus() {
        guard let owner = semanticSearchOwner() else {
            LoomAppUI.toast(L.stickers.semanticJSONLFailed, for: context.window)
            return
        }
        owner.automaticJSONLStatus { [weak self] url, receipt in
            guard let self else { return }
            let state: String
            switch receipt?.status {
            case .started: state = L.stickers.semanticJSONLAutoRunning
            case .completed: state = L.stickers.semanticJSONLAutoCompleted
            case .interrupted: state = L.stickers.semanticJSONLAutoInterrupted
            case .failed: state = L.stickers.semanticJSONLAutoFailed
            case .uncertain: state = L.stickers.semanticJSONLAutoUncertain
            case .noMatches: state = L.stickers.semanticJSONLAutoNoMatches
            case .modelUnavailable: state = L.stickers.semanticJSONLAutoModelUnavailable
            case nil: state = L.stickers.semanticJSONLAutoWaiting
            }
            let counts = receipt.flatMap { $0.status == .interrupted || $0.status == .started ? nil : L.stickers.semanticJSONLAutoCounts("\($0.imported)", "\($0.rejected)", "\($0.unmatched)") } ?? ""
            LoomAppUI.toast(L.stickers.semanticJSONLAutoStatus(state + counts, url?.path ?? ""), for: self.context.window)
        }
    }

    func restoreSemanticIndex(_ name: String) {
        guard let semanticSearch = semanticSearchOwner() else {
            LoomAppUI.toast(L.stickers.semanticRestoreFailed, for: context.window)
            return
        }
        semanticSearch.restoreRecovery(name: name) { restored in
            LoomAppUI.toast(restored ? L.stickers.semanticRestored : L.stickers.semanticRestoreFailed, for: self.context.window)
        }
    }

    func deleteSemanticRecovery(_ name: String) {
        guard let semanticSearch = semanticSearchOwner() else {
            LoomAppUI.toast(L.stickers.semanticDeleteRecoveryFailed, for: context.window)
            return
        }
        semanticSearch.deleteRecovery(name: name) { removed in
            LoomAppUI.toast(removed ? L.stickers.semanticDeleteRecoveryDone : L.stickers.semanticDeleteRecoveryFailed, for: self.context.window)
        }
    }

    func rebuildSemanticIndex() {
        guard let owner = semanticSearchOwner() else {
            LoomAppUI.toast(L.stickers.semanticRebuildFailed, for: context.window)
            return
        }
        let window = context.window
        owner.rebuild { result in
            let text: String
            switch result {
            case .success: text = L.stickers.semanticRebuildStarted
            case .backupLimit: text = L.stickers.semanticRebuildBackupLimit
            case .failure: text = L.stickers.semanticRebuildFailed
            }
            LoomAppUI.toast(text, for: window)
        }
    }

    func exportSemanticFrames() {
        let window = context.window
        FeatureFilePanelsHooks.selectFolder(for: window) { [weak self] path in
            guard let self, let owner = self.semanticSearchOwner() else {
                LoomAppUI.toast(L.stickers.semanticExportFailed, for: window)
                return
            }
            owner.exportFrames(to: URL(fileURLWithPath: path, isDirectory: true)) { success, state, directory in
                guard !state.cancelled else { return }
                let text = success ? L.stickers.semanticExportComplete("\(state.rendered)", "\(state.missing)", directory.path) : (state.storageLimitReached ? L.stickers.semanticExportLimit : (state.externalConflict ? L.stickers.semanticExportConflict : L.stickers.semanticExportFailed))
                LoomAppUI.toast(text, for: window)
            }
        }
    }

    func semanticSearchOwner() -> PanelStickerSemanticSearch? {
        return semanticSearch.modify { current in
            let account = context.account
            if let current, current.owns(account: account) { return current }
            return PanelStickerSemanticSearch.shared(account: account)
        }
    }

    func semanticSearchSignal(_ query: String, languageCode: String, premiumIsBlocked: Bool) -> Signal<([TelegramMediaFile], Bool, Bool, Bool), NoError> {
        guard PanelStickerSemanticSearch.supports(query: query) else { return .single(([], false, false, false)) }
        return PanelStickerOwnerAvailability.observe(queue: prepareQueue, retryDelay: 1, acquire: { [weak self] in
            self?.semanticSearchOwner()
        }) |> mapToSignal { owner -> Signal<([TelegramMediaFile], Bool, Bool, Bool), NoError> in
            guard let owner else { return .single(([], true, false, false)) }
            return owner.search(query, languageCode: languageCode, premiumIsBlocked: premiumIsBlocked) |> map { ($0.files, false, $0.failed, $0.truncated) }
        }
    }
}
