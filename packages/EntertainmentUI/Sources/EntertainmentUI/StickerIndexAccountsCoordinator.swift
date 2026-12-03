import Foundation
import InAppSettings
import SwiftSignalKit
import TelegramCore

public final class StickerIndexAccountsCoordinator {
    private struct Entry {
        let accountId: Int64
        let owner: PanelStickerSemanticSearch
        let worker: PanelStickerIndexWorker
        let state: MetaDisposable
    }

    private var accounts: [Account] = []
    private weak var primary: Account?
    private var language = "en"
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var observer: NSObjectProtocol?
    private var retryScheduled = false

    public init() {
        observer = NotificationCenter.default.addObserver(forName: FastSettings.smartStickerSearchDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.reconcile()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for entry in entries.values {
            entry.state.dispose()
            entry.worker.setEnabled(false)
            SmartStickerIndexStatuses.update(account: entry.accountId, status: .off)
        }
    }

    public func update(accounts: [Account], primary: Account?, language: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.update(accounts: accounts, primary: primary, language: language) }
            return
        }
        self.accounts = accounts
        self.primary = primary
        self.language = language
        reconcile()
    }

    private func reconcile() {
        guard FastSettings.smartStickerSearch else {
            for entry in entries.values {
                entry.state.dispose()
                entry.worker.setEnabled(false)
                SmartStickerIndexStatuses.update(account: entry.accountId, status: .off)
            }
            for account in accounts { SmartStickerIndexStatuses.update(account: account.id.int64, status: .off) }
            entries.removeAll()
            return
        }
        let active = Set(accounts.map(ObjectIdentifier.init))
        for key in Array(entries.keys) where !active.contains(key) {
            if let entry = entries.removeValue(forKey: key) {
                entry.state.dispose()
                entry.worker.setEnabled(false)
                SmartStickerIndexStatuses.update(account: entry.accountId, status: .off)
            }
        }
        var conflict = false
        for account in accounts {
            let key = ObjectIdentifier(account)
            if entries[key] == nil {
                guard let owner = PanelStickerSemanticSearch.shared(account: account) else {
                    conflict = true
                    SmartStickerIndexStatuses.update(account: account.id.int64, status: .accountBusy)
                    continue
                }
                let worker = owner.indexWorker(language: language)
                let state = MetaDisposable()
                entries[key] = Entry(accountId: account.id.int64, owner: owner, worker: worker, state: state)
                state.set((worker.state |> deliverOnMainQueue).start(next: { [weak self, weak worker] value in
                    guard let self, let worker, self.entries[key]?.worker === worker else { return }
                    SmartStickerIndexStatuses.update(account: account.id.int64, status: Self.status(value))
                }))
            }
            if let worker = entries[key]?.worker {
                worker.setLanguage(language)
                worker.setForegroundEligible(account === primary)
                worker.setEnabled(true)
            }
        }
        if conflict && !retryScheduled {
            retryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.retryScheduled = false
                self.reconcile()
            }
        }
    }

    private static func status(_ state: PanelStickerIndexWorkerState) -> SmartStickerIndexStatus {
        switch state {
        case .disabled: return .off
        case .loading: return .loading
        case .unavailable: return .unavailable
        case let .indexing(done, total): return .indexing(done: done, total: total)
        case let .failed(skipped): return .failed(skipped: skipped)
        case .ready: return .ready
        case let .paused(reason):
            switch reason {
            case .backgroundActivity: return .background
            case .thermal: return .thermal
            case .lowPower: return .lowPower
            case .externalPower: return .externalPower
            case .quota: return .quota
            case .cacheBusy: return .cacheBusy
            case .tooManyStickers: return .tooManyStickers
            case .incompatibleModel: return .incompatibleModel
            case .languageMismatch: return .languageMismatch
            case .unreadableCache: return .unreadableCache
            case .persistence: return .persistence
            }
        }
    }
}
