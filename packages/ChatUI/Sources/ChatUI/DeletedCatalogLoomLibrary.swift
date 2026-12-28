import Foundation
import PlatformServices
import HiddenChats
import InAppSettings
import InputDataUI
import LoomCore
import LoomTelegram
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramTheme
import TelegramUtils

final class DeletedCatalogLoomLibrary: LoomBoundLibrary {
    private let session: Session

    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context else { return nil }
        session = Session(context: context)
    }

    func bind(_ screen: inout LoomScreenConfiguration) {
        let session = self.session
        let libraries = LoomLibraries([LoomTelegramLibraries.deletedCatalog])
        libraries.bindSource("deletedCatalog.state") { session.observe($0.update) }
        libraries.bindSource("deletedCatalog.result") { emit in
            let disposable = session.resultState.get().start(next: emit.update)
            return { disposable.dispose() }
        }
        libraries.bindSource("deletedCatalog.exportState") { emit in
            let disposable = session.exportState.get().start(next: emit.update)
            return { disposable.dispose() }
        }
        libraries.bindSource("deletedCatalog.restoreState") { emit in
            let disposable = session.restore.state.get().start(next: emit.update)
            return { disposable.dispose() }
        }
        libraries.bindAction("deletedCatalog.restore") { (action: String, _: LoomCall) in
            switch action {
            case "choose": session.restore.choose()
            case "apply": session.restore.apply(recordsOnly: false)
            case "recordsOnly": session.restore.apply(recordsOnly: true)
            case "chooseAttachments": session.restore.chooseAttachments()
            case "discard": session.restore.discard()
            default: break
            }
        }
        libraries.bindAction("deletedCatalog.search") { (value: String, _: LoomCall) in session.search(value) }
        libraries.bindAction("deletedCatalog.open") { (value: String, _: LoomCall) in session.open(value) }
        libraries.bindAction("deletedCatalog.closeResult") { _ in session.closeResult() }
        libraries.bindAction("deletedCatalog.prepareClear") { (value: String, _: LoomCall) in session.prepareClear(value) }
        libraries.bindAction("deletedCatalog.confirmClear") { _ in session.confirmClear() }
        libraries.bindAction("deletedCatalog.export") { _ in session.export() }
        screen.libraries = libraries
    }

    private final class Session {
        private let context: any AccountContextProtocol
        private let state = ValuePromise<Value>(.record(["ready": .bool(false), "failed": .bool(false), "rows": .list([])]), ignoreRepeated: true)
        let resultState = ValuePromise<Value>(.record(["visible": .bool(false), "author": .string(""), "date": .string(""), "text": .string("")]), ignoreRepeated: true)
        let exportState = ValuePromise<Value>(.record(["busy": .bool(false), "status": .string("")]), ignoreRepeated: true)
        private let access = MetaDisposable()
        private let exportPeers = MetaDisposable()
        private let restrictionWatch = MetaDisposable()
        private var resultSelection = DeletedCatalogResultSelection()
        private var epoch: UInt64 = 0
        private var query = ""
        private var pending: DispatchWorkItem?
        private var cancellation: Atomic<Bool>?
        private var peers = Set<PeerId>()
        private var visiblePeers = Set<PeerId>()
        private var catalogThrough: Int64?
        private var clearRequest: DeletedCatalogClearSelection?
        private var permitted = false
        private var exportBusy = false
        private var exportCancellation: Atomic<Bool>?
        private var exportRestricted = Set<PeerId>()
        lazy var restore = LocalMessageArchiveRestoreSession(context: context, allowed: { [weak self] peer in self?.allowed(peer) == true })

        init(context: any AccountContextProtocol) { self.context = context }

        private func allowed(_ peer: PeerId? = nil) -> Bool {
            guard permitted, FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal, !context.isSupport,
                  !context.sharedContext.lockState.isLocked,
                  let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded,
                  let archive = AppActions.perform(.archiveLockSession, context) else { return false }
            let status = archive.state.status(context.account.id)
            guard status == .disabled || status == .unlocked else { return false }
            return peer.map(visibility.isVisible) ?? true
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            let subscriber = state.get().start(next: update)
            let hidden = HiddenChatsContext.context(for: context.account)
            let locked = context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged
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
                self?.restore.discard()
                self?.epoch &+= 1
                self?.pending?.cancel()
                _ = self?.cancellation?.swap(true)
                _ = self?.exportCancellation?.swap(true)
                self?.exportPeers.set(nil)
                self?.restrictionWatch.set(nil)
                self?.resultSelection.replace([])
                self?.closeResult()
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
            restrictionWatch.set(nil)
            resultSelection.replace([])
            closeResult()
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
                var databaseId: String?
                guard let result = LocalDeletedMessagesJournal.scanCatalog(search: query, fetch: { cursor, through in
                    let page = LocalDeletedMessagesJournal.shared.catalogPage(account: account, after: cursor, through: through)
                    if case let .success(value) = page { snapshot = value.through; databaseId = value.databaseId }
                    return page
                }, isCancelled: { cancelled.with { $0 } }) else { return }
                let through = snapshot
                let identity = databaseId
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
                            self.watchRestrictions(ids: ids, initialPeers: peers, request: request)
                            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty, let through, let identity else {
                                self.render(entries: entries, knownPeers: peers, matches: [], query: query, through: through, request: request)
                                return
                            }
                            let allowedPeers = Set(ids.filter { id in
                                self.allowed(id) && (peers[id].map { $0.restrictionText(self.context.contentSettings) == nil } ?? true)
                            }.map { $0.toInt64() })
                            DispatchQueue.global(qos: .utility).async { [weak self] in
                                guard let matches = LocalDeletedMessagesJournal.scanMatches(search: query, allowedPeers: allowedPeers, through: through, databaseId: identity, fetch: { cursor, upper in
                                    LocalDeletedMessagesJournal.shared.searchPage(account: account, after: cursor, through: upper)
                                }, isCancelled: { cancelled.with { $0 } }) else { return }
                                DispatchQueue.main.async { [weak self] in
                                    guard let self, self.epoch == request, self.allowed() else { return }
                                    switch matches {
                                    case .failure:
                                        self.state.set(.record(["ready": .bool(true), "failed": .bool(true), "rows": .list([])]))
                                    case let .success(records):
                                        let latest = self.context.account.postbox.transaction { transaction -> [PeerId: Peer] in
                                            var result: [PeerId: Peer] = [:]
                                            for id in ids { result[id] = transaction.getPeer(id) }
                                            return result
                                        }
                                        _ = (latest |> deliverOnMainQueue).startStandalone(next: { [weak self] currentPeers in
                                            guard let self, self.epoch == request, self.allowed() else { return }
                                            self.render(entries: entries, knownPeers: currentPeers, matches: records, query: query, through: through, request: request)
                                        })
                                    }
                                }
                            }
                        })
                    }
                }
            }
            pending = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2, execute: work)
        }

        private func render(entries: [LocalDeletedMessagesJournal.CatalogEntry], knownPeers: [PeerId: Peer], matches: [MessageSavingRecord], query: String, through: Int64?, request: UInt64) {
            guard epoch == request, allowed() else { return }
            catalogThrough = through
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let entriesById = Dictionary(uniqueKeysWithValues: entries.map { ($0.peer, $0) })
            var rows: [Value] = []
            for entry in entries {
                let id = PeerId(entry.peer)
                guard allowed(id) else { continue }
                let identifier = String(entry.peer)
                if let peer = knownPeers[id], peer.restrictionText(context.contentSettings) != nil {
                    guard trimmed.isEmpty || identifier.localizedCaseInsensitiveContains(trimmed) else { continue }
                    visiblePeers.insert(id)
                    rows.append(.record(["id": .string(identifier), "peer": .string(identifier), "title": .string(L.chat.deletedCatalogUnavailable + " " + identifier), "count": .string(String(entry.count)), "preview": .string(""), "available": .bool(false)]))
                    continue
                }
                let title = knownPeers[id]?.displayTitle ?? (entry.latest.authorName.isEmpty ? L.chat.deletedCatalogUnavailable + " " + identifier : entry.latest.authorName)
                guard deletedCatalogRowMatchesSearch(trimmed, title: title, identifier: identifier, matchesContent: entry.matchesSearch) else { continue }
                visiblePeers.insert(id)
                peers.insert(id)
                rows.append(.record(["id": .string(identifier), "peer": .string(identifier), "title": .string(title), "count": .string(String(entry.count)), "preview": .string(entry.latest.text), "available": .bool(true)]))
            }
            resultSelection.replace(matches.filter { record in
                let id = PeerId(record.peerId)
                return allowed(id) && (knownPeers[id].map { $0.restrictionText(context.contentSettings) == nil } ?? true)
            })
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            for record in matches {
                let id = PeerId(record.peerId)
                guard allowed(id), let entry = entriesById[record.peerId] else { continue }
                if let peer = knownPeers[id], peer.restrictionText(context.contentSettings) != nil { continue }
                let identifier = String(record.peerId)
                let title = knownPeers[id]?.displayTitle ?? (entry.latest.authorName.isEmpty ? L.chat.deletedCatalogUnavailable + " " + identifier : entry.latest.authorName)
                var detail = record.authorName
                if !detail.isEmpty { detail += " · " }
                detail += formatter.string(from: Date(timeIntervalSince1970: TimeInterval(record.date)))
                let rowId = DeletedCatalogResultSelection.key(record)
                visiblePeers.insert(id)
                peers.insert(id)
                rows.append(.record(["id": .string(rowId), "peer": .string(identifier), "title": .string(title), "count": .string(detail), "preview": .string(record.text), "available": .bool(true)]))
            }
            state.set(.record(["ready": .bool(true), "failed": .bool(false), "rows": .list(rows)]))
        }

        private func watchRestrictions(ids: [PeerId], initialPeers: [PeerId: Peer], request: UInt64) {
            guard !ids.isEmpty else { return }
            let initial = Dictionary(uniqueKeysWithValues: ids.map { id in
                (id, initialPeers[id].map { $0.restrictionText(context.contentSettings) != nil } ?? false)
            })
            var tracker = DeletedCatalogRestrictionTracker(baseline: initial)
            let keys = ids.map { PostboxViewKey.peer(peerId: $0, components: [.cachedData]) }
            restrictionWatch.set((context.account.postbox.combinedView(keys: keys) |> deliverOnMainQueue).start(next: { [weak self] views in
                guard let self, self.epoch == request else { return }
                let current = Dictionary(uniqueKeysWithValues: ids.map { id in
                    let key = PostboxViewKey.peer(peerId: id, components: [.cachedData])
                    let peer = (views.views[key] as? PeerView)?.peers[id]
                    return (id, peer.map { $0.restrictionText(self.context.contentSettings) != nil } ?? false)
                })
                if tracker.changed(current) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.epoch == request else { return }
                        self.reload()
                    }
                }
            }))
        }

        func open(_ value: String) {
            if let selection = resultSelection.begin(value) {
                let record = selection.record
                let peer = PeerId(record.peerId)
                guard peers.contains(peer), allowed(peer) else { return }
                let request = epoch
                let signal = context.account.postbox.transaction { $0.getPeer(peer) }
                _ = (signal |> deliverOnMainQueue).startStandalone(next: { [weak self] latestPeer in
                    guard let self, self.epoch == request, self.allowed(peer), self.resultSelection.isCurrent(selection),
                          latestPeer.map({ $0.restrictionText(self.context.contentSettings) == nil }) ?? true else { return }
                    let formatter = DateFormatter()
                    formatter.dateStyle = .medium
                    formatter.timeStyle = .short
                    let date = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(record.date)))
                    self.resultState.set(.record(["visible": .bool(true), "author": .string(record.authorName), "date": .string(date), "text": .string(record.text)]))
                })
                return
            }
            guard let raw = Int64(value) else { return }
            let peer = PeerId(raw)
            guard peers.contains(peer), allowed(peer) else { return }
            LoomScreens.open("chat.deleted_archive", context: context, native: ["peerId": peer], presentation: .modal)
        }

        func closeResult() {
            resultSelection.cancel()
            resultState.set(.record(["visible": .bool(false), "author": .string(""), "date": .string(""), "text": .string("")]))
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
                if !success { LoomAppUI.infoAbove(L.chat.deletedArchiveFailed, for: self.context.window) }
            }
        }

        func export() {
            guard allowed(), !exportBusy else { return }
            let request = epoch
            let panel = PlatformSavePanelRequest(nameFieldStringValue: "Telegram Saved Messages", canCreateDirectories: true)
            exportBusy = true
            publishExport("preparing")
            Platform.current.filePanels.save(panel, host: .sheet(window: context.window)) { [weak self] response in
                guard let self else { return }
                guard let destination = response.value, self.epoch == request, self.allowed() else {
                    self.finishExport("")
                    return
                }
                let cancelled = Atomic(value: false)
                self.exportCancellation = cancelled
                let account = self.context.peerId.toInt64()
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard let editResult = LocalEditHistoryJournal.shared.backupPeers(account: account, isCancelled: { cancelled.with { $0 } }),
                          case let .success(rawEditPeers) = editResult else {
                        DispatchQueue.main.async { [weak self] in self?.finishExport("failed") }
                        return
                    }
                    let editPeers = Set(rawEditPeers.map { PeerId($0) })
                    guard let result = LocalDeletedMessagesJournal.scanCatalog(search: "", fetch: { cursor, through in
                              LocalDeletedMessagesJournal.shared.catalogPage(account: account, after: cursor, through: through)
                          }, isCancelled: { cancelled.with { $0 } }), case let .success(entries) = result else {
                        DispatchQueue.main.async { [weak self] in self?.finishExport("failed") }
                        return
                    }
                    let ids = editPeers.union(entries.map { PeerId($0.peer) })
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.exportIsAllowed(request, cancelled) else { self?.finishExport("failed"); return }
                        if ids.isEmpty {
                            self.performExport(account: account, destination: destination, ids: ids, request: request, cancelled: cancelled)
                            return
                        }
                        let keys = ids.map { PostboxViewKey.peer(peerId: $0, components: [.cachedData]) }
                        var started = false
                        self.exportPeers.set((self.context.account.postbox.combinedView(keys: keys) |> deliverOnMainQueue).start(next: { [weak self] views in
                            guard let self else { return }
                            guard self.exportIsAllowed(request, cancelled) else {
                                if started { _ = cancelled.swap(true) } else { self.finishExport("failed") }
                                return
                            }
                            let restricted = Set(ids.filter { id in
                                let key = PostboxViewKey.peer(peerId: id, components: [.cachedData])
                                let peer = (views.views[key] as? PeerView)?.peers[id]
                                return peer?.restrictionText(self.context.contentSettings) != nil
                            })
                            if started {
                                if restricted != self.exportRestricted { _ = cancelled.swap(true) }
                            } else {
                                started = true
                                self.exportRestricted = restricted
                                self.performExport(account: account, destination: destination, ids: ids, request: request, cancelled: cancelled)
                            }
                        }))
                    }
                }
            }
        }

        private func performExport(account: Int64, destination: URL, ids: Set<PeerId>, request: UInt64, cancelled: Atomic<Bool>) {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let scoped = destination.startAccessingSecurityScopedResource()
                defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
                let status: String
                do {
                    _ = try LocalMessageBackupExporter.export(account: account, to: destination, attachmentsRoot: MessageSavingBridge.savedAttachmentsDirectory, deleted: .shared, edits: .shared, isPeerAllowed: { [weak self] raw in
                        let id = PeerId(raw)
                        return DispatchQueue.main.sync { self?.exportIsAllowed(request, cancelled) == true && ids.contains(id) && self?.exportRestricted.contains(id) == false && self?.allowed(id) == true }
                    }, isAllowed: { [weak self] in
                        DispatchQueue.main.sync { self?.exportIsAllowed(request, cancelled) == true }
                    }, validatePublication: { [weak self] in
                        guard let self, self.exportIsAllowed(request, cancelled) else { throw LocalMessageBackupExporter.ExportError.accessChanged }
                        guard ids.allSatisfy({ !self.exportRestricted.contains($0) && self.allowed($0) }) else { throw LocalMessageBackupExporter.ExportError.peerUnavailable }
                    })
                    status = "done"
                } catch LocalMessageBackupExporter.ExportError.peerUnavailable {
                    status = "peerUnavailable"
                } catch LocalMessageBackupExporter.ExportError.accessChanged {
                    status = "accessChanged"
                } catch {
                    status = "failed"
                }
                DispatchQueue.main.async { [weak self] in self?.finishExport(status) }
            }
        }

        private func exportIsAllowed(_ request: UInt64, _ cancelled: Atomic<Bool>) -> Bool {
            return !cancelled.with { $0 } && epoch == request && allowed()
        }

        private func publishExport(_ status: String) {
            exportState.set(.record(["busy": .bool(exportBusy), "status": .string(status)]))
        }

        private func finishExport(_ status: String) {
            exportPeers.set(nil)
            exportBusy = false
            exportCancellation = nil
            exportRestricted.removeAll()
            publishExport(status)
        }

        deinit { pending?.cancel(); _ = cancellation?.swap(true); _ = exportCancellation?.swap(true); access.dispose(); exportPeers.dispose(); restrictionWatch.dispose() }
    }
}
