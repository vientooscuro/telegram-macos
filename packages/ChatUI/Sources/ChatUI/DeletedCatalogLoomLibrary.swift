import Foundation
import AlertsUI
import HiddenChats
import InAppSettings
import InputDataUI
import LoomCore
import LoomTelegram
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

enum DeletedCatalogLoomLibrary {
    static func make(context: any AccountContextProtocol) -> LoomLibraries {
        let session = Session(context: context)
        let libraries = LoomLibraries([LoomTelegramLibraries.deletedCatalog])
        libraries.implementSource("deletedCatalog.state") { _, _, update in session.observe(update) }
        libraries.implementAction("deletedCatalog.search") { args, _ in
            session.search(args.first?.asString ?? "")
        }
        libraries.implementAction("deletedCatalog.open") { args, _ in
            guard let value = args.first?.asString, let raw = Int64(value) else { return }
            session.open(PeerId(raw))
        }
        libraries.implementAction("deletedCatalog.prepareClear") { args, _ in
            session.prepareClear(args.first?.asString ?? "")
        }
        libraries.implementAction("deletedCatalog.confirmClear") { _, _ in
            session.confirmClear()
        }
        return libraries
    }

    private final class Session {
        private let context: any AccountContextProtocol
        private let state = ValuePromise<Value>(.record(["ready": .bool(false), "failed": .bool(false), "rows": .list([])]), ignoreRepeated: true)
        private let access = MetaDisposable()
        private var epoch: UInt64 = 0
        private var query = ""
        private var pending: DispatchWorkItem?
        private var cancellation: Atomic<Bool>?
        private var peers = Set<PeerId>()
        private var visiblePeers = Set<PeerId>()
        private var catalogThrough: Int64?
        private var clearRequest: DeletedCatalogClearSelection?
        private var permitted = false

        init(context: any AccountContextProtocol) { self.context = context }

        private func allowed(_ peer: PeerId? = nil) -> Bool {
            guard permitted, FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal, !context.isSupport,
                  ChatUIHooks.shared.appIsLockedValue() == false,
                  let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded,
                  let archive = AppActions.perform(.archiveLockSession, context) else { return false }
            let status = archive.state.status(context.account.id)
            guard status == .disabled || status == .unlocked else { return false }
            return peer.map(visibility.isVisible) ?? true
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            let subscriber = state.get().start(next: update)
            let hidden = HiddenChatsContext.context(for: context.account)
            let locked = ChatUIHooks.shared.appIsLocked() ?? .single(true)
            let selected = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
            let archive = AppActions.perform(.archiveLockSession, context)
            let archiveChanges: Signal<ArchiveLockSession.State?, NoError> = archive.map { $0.changes |> map(Optional.some) } ?? .single(nil)
            let changes = combineLatest(hidden.visibilityWhenLoaded, locked, selected, FastSettings.showDeletedMessagesChanged, archiveChanges, LocalDeletedMessagesJournal.shared.changes)
            let frozen = BookmarkAccessScope.frozenStatus(context: context)
            access.set((combineLatest(changes, frozen) |> deliverOnMainQueue).start(next: { [weak self] change, frozen in
                guard let self else { return }
                let (_, locked, selected, enabled, archiveState, _) = change
                let status = archiveState?.status(self.context.account.id)
                self.permitted = !locked && !frozen && selected == self.context.account.id && enabled && (status == .disabled || status == .unlocked)
                self.reload()
            }))
            return { [weak self] in
                subscriber.dispose()
                self?.access.set(nil)
                self?.permitted = false
                self?.epoch &+= 1
                self?.pending?.cancel()
                _ = self?.cancellation?.swap(true)
            }
        }

        func search(_ text: String) {
            guard query != text else { return }
            query = text
            reload()
        }

        private func reload() {
            epoch &+= 1
            let request = epoch
            pending?.cancel()
            _ = cancellation?.swap(true)
            peers.removeAll()
            visiblePeers.removeAll()
            catalogThrough = nil
            clearRequest = nil
            state.set(.record(["ready": .bool(false), "failed": .bool(false), "rows": .list([])]))
            guard allowed() else { return }
            let query = self.query
            let account = context.peerId.toInt64()
            let cancelled = Atomic(value: false)
            cancellation = cancelled
            let work = DispatchWorkItem { [weak self] in
                var snapshot: Int64?
                guard let result = LocalDeletedMessagesJournal.scanCatalog(search: query, fetch: { cursor, through in
                    let page = LocalDeletedMessagesJournal.shared.catalogPage(account: account, after: cursor, through: through)
                    if case let .success(value) = page { snapshot = value.through }
                    return page
                }, isCancelled: { cancelled.with { $0 } }) else { return }
                let through = snapshot
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == request, self.allowed() else { return }
                    switch result {
                    case .failure:
                        self.state.set(.record(["ready": .bool(true), "failed": .bool(true), "rows": .list([])]))
                    case let .success(entries):
                        let ids = entries.map { PeerId($0.peer) }
                        let signal = self.context.account.postbox.transaction { transaction -> [PeerId: Peer] in
                            var peers: [PeerId: Peer] = [:]
                            for id in ids { peers[id] = transaction.getPeer(id) }
                            return peers
                        }
                        _ = (signal |> deliverOnMainQueue).startStandalone(next: { [weak self] peers in
                            guard let self, self.epoch == request, self.allowed() else { return }
                            self.catalogThrough = through
                            var rows: [Value] = []
                            for entry in entries {
                                let id = PeerId(entry.peer)
                                guard self.allowed(id) else { continue }
                                guard let peer = peers[id] else {
                                    let identifier = String(entry.peer)
                                    let title = entry.latest.authorName.isEmpty ? L.chat.deletedCatalogUnavailable + " " + identifier : entry.latest.authorName
                                    guard entry.matchesSearch || title.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) || identifier.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                                    self.visiblePeers.insert(id)
                                    self.peers.insert(id)
                                    rows.append(.record(["id": .string(identifier), "title": .string(title), "count": .string(String(entry.count)), "preview": .string(entry.latest.text), "available": .bool(true)]))
                                    continue
                                }
                                guard peer.restrictionText(self.context.contentSettings) == nil else {
                                    let identifier = String(entry.peer)
                                    guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || identifier.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                                    self.visiblePeers.insert(id)
                                    rows.append(.record(["id": .string(identifier), "title": .string(L.chat.deletedCatalogUnavailable + " " + identifier), "count": .string(String(entry.count)), "preview": .string(""), "available": .bool(false)]))
                                    continue
                                }
                                let title = peer.displayTitle
                                guard entry.matchesSearch || title.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                                self.visiblePeers.insert(id)
                                self.peers.insert(id)
                                rows.append(.record(["id": .string(String(entry.peer)), "title": .string(title), "count": .string(String(entry.count)), "preview": .string(entry.latest.text), "available": .bool(true)]))
                            }
                            self.state.set(.record(["ready": .bool(true), "failed": .bool(false), "rows": .list(rows)]))
                        })
                    }
                }
            }
            pending = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2, execute: work)
        }

        func open(_ peer: PeerId) {
            guard peers.contains(peer), allowed(peer) else { return }
            LoomScreens.open("chat.deleted_archive", context: context, native: ["peerId": peer], presentation: .modal)
        }

        func prepareClear(_ target: String) {
            clearRequest = nil
            guard allowed(), let through = catalogThrough else { return }
            let displayed = Set(visiblePeers.filter { allowed($0) }.map { $0.toInt64() })
            clearRequest = DeletedCatalogClearSelection.prepare(target: target, displayed: displayed, epoch: epoch, through: through)
        }

        func confirmClear() {
            guard let request = clearRequest else { return }
            clearRequest = nil
            let displayed = Set(visiblePeers.filter { allowed($0) }.map { $0.toInt64() })
            guard allowed(), request.isValid(epoch: epoch, displayed: displayed) else { return }
            LocalDeletedMessagesJournal.shared.clear(account: context.peerId.toInt64(), peers: request.peers, through: request.through) { [weak self] success in
                guard let self, self.allowed() else { return }
                if !success { alert(for: self.context.window, info: L.chat.deletedArchiveFailed) }
            }
        }

        deinit { pending?.cancel(); _ = cancellation?.swap(true); access.dispose() }
    }
}
