import DocumentXPC
import CommonCrypto
import Foundation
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

final class DeletedArchiveLoomLibrary: LoomBoundLibrary {
    static func sourceIdentity(origin: URL, token: String) -> Data {
        var bytes = Array(origin.absoluteString.utf8)
        bytes.append(0)
        bytes.append(contentsOf: token.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return Data(digest)
    }

    static func needsCursorReset(previous: Data?, current: Data) -> Bool {
        return previous != current
    }

    struct RunControl {
        private(set) var running = false
        private(set) var retries = 0

        mutating func start() -> Bool {
            guard !running else { return false }
            running = true
            retries = 0
            return true
        }

        mutating func cancel() {
            running = false
        }

        mutating func retry() -> Bool {
            guard running else { return false }
            guard retries < 2 else {
                running = false
                return false
            }
            retries += 1
            return true
        }

        mutating func accepted(hasMore: Bool) -> Bool {
            guard running else { return false }
            retries = 0
            running = hasMore
            return running
        }
    }

    final class SessionStore<Key: Hashable, Item: AnyObject> {
        private final class WeakItem {
            weak var item: Item?
            init(_ item: Item) { self.item = item }
        }

        private var items: [Key: Item] = [:]
        private var idle: [Key: WeakItem] = [:]
        private var offsets: [Key: Int] = [:]
        private var sources: [Key: Data] = [:]
        private var previews: [Key: Snapshot] = [:]
        private var previewOrder: [Key] = []
        private(set) var generation: UInt64 = 0

        func preview(for key: Key) -> Snapshot? {
            guard let preview = previews[key] else { return nil }
            previewOrder.removeAll { $0 == key }
            previewOrder.append(key)
            return preview
        }

        func source(for key: Key) -> Data? { sources[key] }

        func offset(for key: Key) -> Int? {
            let offset = offsets[key] ?? 0
            return offset < 0 ? nil : offset
        }

        func item(for key: Key, create: () -> Item) -> Item {
            if let item = items[key] { return item }
            if let item = idle.removeValue(forKey: key)?.item {
                items[key] = item
                return item
            }
            let item = create()
            items[key] = item
            return item
        }

        func remove(_ key: Key, item: Item, offset: Int?, source: Data? = nil, preview: Snapshot? = nil, allowed: Bool = true, generation: UInt64? = nil) {
            guard items[key] === item else { return }
            let allowed = allowed && (generation == nil || generation == self.generation)
            let preview = allowed ? preview : nil
            offsets[key] = preview == nil ? 0 : (offset ?? -1)
            sources[key] = allowed ? source : nil
            previewOrder.removeAll { $0 == key }
            previews[key] = preview
            if preview != nil { previewOrder.append(key) }
            while previewOrder.count > 4 {
                let evicted = previewOrder.removeFirst()
                previews.removeValue(forKey: evicted)
                offsets[evicted] = 0
                sources.removeValue(forKey: evicted)
            }
            idle[key] = WeakItem(item)
            items.removeValue(forKey: key)
        }

        func clearPreviews() {
            generation &+= 1
            for key in previews.keys {
                offsets[key] = 0
                sources.removeValue(forKey: key)
            }
            previews.removeAll()
            previewOrder.removeAll()
        }
    }

    struct Pagination {
        private(set) var messages: [DocumentRelayArchiveMessage] = []
        private(set) var hasIncompleteMetadata = false
        private(set) var hasUnsupportedMedia = false
        private(set) var nextOffset: Int?
        private(set) var nextCursor: DocumentRelayArchiveCursor?
        private(set) var usesKeyset: Bool?
        private(set) var hasLoaded: Bool
        private var seen = Set<Int32>()

        init(offset: Int? = 0) {
            nextOffset = offset
            usesKeyset = offset == 0 ? nil : false
            hasLoaded = offset != 0
        }

        var hasMore: Bool {
            return hasLoaded && nextOffset != nil
        }

        mutating func append(_ page: DocumentRelayArchivePage) {
            hasIncompleteMetadata = hasIncompleteMetadata || page.messages.contains { $0.metadata?.incomplete == true }
            hasUnsupportedMedia = hasUnsupportedMedia || page.messages.contains { $0.mediaUnsupported }
            for message in page.messages where messages.count < 200 && seen.insert(message.messageId).inserted {
                messages.append(message)
            }
            hasLoaded = true
            usesKeyset = page.paginationVersion == 1
            nextCursor = page.nextCursor
            nextOffset = page.hasMore ? page.nextOffset : nil
        }

        mutating func reset() {
            self = Pagination()
        }

        mutating func reconcileSource(previous: Data?, current: Data) -> Bool {
            guard DeletedArchiveLoomLibrary.needsCursorReset(previous: previous, current: current) else { return false }
            reset()
            return true
        }
    }

    struct Snapshot {
        let pagination: Pagination
        let scanned: Int
        let found: Int
        let source: Data

        func matches(source: Data) -> Bool { self.source == source }
    }

    static func isAvailable(context: any AccountContextProtocol, peer: Peer, cachedData: CachedPeerData?) -> Bool {
        return canUseArchive(context: context, peerId: peer.id, archive: AppActions.perform(.archiveLockSession, context))
            && peer.restrictionText(context.contentSettings) == nil
    }

    private struct SessionKey: Hashable {
        let account: Int64
        let peer: Int64
    }

    private static let sessions = SessionStore<SessionKey, Session>()
    private static let automaticScheduler = ArchiveAutomaticRestoreScheduler(limit: 2)
    private static let lockObservation = MetaDisposable()
    private static let accountObservation = MetaDisposable()
    private static var observingCacheLifecycle = false

    private let boundSession: Session

    init?(_ arguments: LoomScreenArguments) {
        guard Thread.isMainThread, let context = arguments.context, let peerId = arguments.peer() else { return nil }
        boundSession = Self.session(context: context, peerId: peerId)
    }

    func bind(_ screen: inout LoomScreenConfiguration) {
        let session = self.boundSession
        let libraries = LoomLibraries([LoomTelegramLibraries.deletedArchive])
        libraries.bindSource("deletedArchive.state") { session.observe($0.update) }
        libraries.bindAction("deletedArchive.load") { _ in session.load() }
        libraries.bindAction("deletedArchive.cancel") { _ in session.cancel() }
        libraries.bindAction("deletedArchive.retryLocal") { _ in session.retryLocal() }
        screen.libraries = libraries
    }

    static func beginAutomatic(context: any AccountContextProtocol, peerId: PeerId) -> Disposable {
        precondition(Thread.isMainThread)
        if !context.isFrozen, !context.isExternal, !context.isSupport {
            let accountPeerId = context.peerId
            _ = context.account.postbox.transaction { transaction in
                guard (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId else { return }
                DeletedArchiveHistoryImport.removeInvalidRestoredMessages(in: transaction, peerId: peerId)
            }.startStandalone()
        }
        let session = session(context: context, peerId: peerId)
        session.attachAutomatic()
        return ActionDisposable { [weak session] in
            if Thread.isMainThread {
                session?.detachAutomatic()
            } else {
                DispatchQueue.main.async { session?.detachAutomatic() }
            }
        }
    }

    static func beginBackgroundRestore(context: any AccountContextProtocol, peerId: PeerId, completion: @escaping (Bool) -> Void) -> Disposable {
        precondition(Thread.isMainThread)
        let item = Session(context: context, peerId: peerId, offset: nil, source: nil, preview: nil, generation: 0, backgroundCompletion: completion)
        item.attachBackground()
        return ActionDisposable {
            if Thread.isMainThread { item.cancelBackground() }
            else { DispatchQueue.main.async { item.cancelBackground() } }
        }
    }

    private static func session(context: any AccountContextProtocol, peerId: PeerId) -> Session {
        observeCacheLifecycle(context: context)
        let key = SessionKey(account: context.account.id.int64, peer: peerId.toInt64())
        let session = sessions.item(for: key) { Session(context: context, peerId: peerId, offset: sessions.offset(for: key), source: sessions.source(for: key), preview: sessions.preview(for: key), generation: sessions.generation) }
        session.onIdle = { [weak session] in
            guard let session else { return }
            sessions.remove(key, item: session, offset: session.nextOffset, source: session.source, preview: session.snapshot, allowed: session.mayCache, generation: session.cacheGeneration)
        }
        return session
    }

    private static func observeCacheLifecycle(context: any AccountContextProtocol) {
        guard !observingCacheLifecycle else { return }
        observingCacheLifecycle = true
        let locked = context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged
        lockObservation.set((locked |> deliverOnMainQueue).start(next: { locked in
            if locked { sessions.clearPreviews() }
        }))
        var observed = false
        var previous: AccountRecordId?
        let active = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
        accountObservation.set((active |> deliverOnMainQueue).start(next: { account in
            if observed && previous != account { sessions.clearPreviews() }
            observed = true
            previous = account
        }))
    }

    private static func canUseArchive(context: any AccountContextProtocol, peerId: PeerId, archive: ArchiveLockSession?) -> Bool {
        guard FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal, !context.isSupport,
              !context.sharedContext.lockState.isLocked,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded,
              let archive else {
            return false
        }
        guard BookmarkArchiveAccess.allows(archive.state, accountId: context.account.id) else { return false }
        return visibility.isVisible(peerId)
    }

    static func archivePeer(peer: Peer, cachedData: CachedPeerData?, accountPeerId: PeerId, contentSettings: ContentSettings) -> DocumentRelayArchivePeer? {
        guard peer.restrictionText(contentSettings) == nil else { return nil }
        let id = peer.id.id._internalGetInt64Value()
        guard id > 0 else { return nil }
        switch (peer, cachedData) {
        case let (user as TelegramUser, _):
            guard user.id.namespace == Namespaces.Peer.CloudUser, !user.isDeleted else { return nil }
            return .user(id)
        case let (group as TelegramGroup, _):
            guard group.id.namespace == Namespaces.Peer.CloudGroup,
                  group.membership == .Member, group.migrationReference == nil,
                  !group.flags.contains(.deactivated) else { return nil }
            return .group(id)
        case let (channel as TelegramChannel, _):
            guard channel.id.namespace == Namespaces.Peer.CloudChannel,
                  channel.participationStatus == .member,
                  (cachedData as? CachedChannelData)?.isNotAccessible != true else { return nil }
            return .channel(id)
        default:
            return nil
        }
    }

    private final class Session {
        private let context: any AccountContextProtocol
        private let peerId: PeerId
        private let archive: ArchiveLockSession?
        private let state = ValuePromise<Value>(.record(["status": .string("blocked"), "metadataIncomplete": .bool(false), "unsupportedMedia": .bool(false), "rows": .list([]), "more": .bool(false), "remote": .bool(false), "localMore": .bool(false), "localLoading": .bool(false), "scanned": .string("0"), "found": .string("0")]), ignoreRepeated: true)
        private let accessDisposable = MetaDisposable()
        private let historyImport = MetaDisposable()
        private let localHistoryImport = MetaDisposable()
        private var localImportControl = LocalArchiveImportControl()
        private let mediaQueue: DeletedArchiveRelayMediaQueue
        var onIdle: (() -> Void)?
        let cacheGeneration: UInt64
        var nextOffset: Int? { pagination.nextOffset }
        var mayCache: Bool { DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: archive) }
        private(set) var source: Data?
        var snapshot: Snapshot? {
            guard let source, pagination.hasLoaded else { return nil }
            return Snapshot(pagination: pagination, scanned: scanned, found: found, source: source)
        }
        private var observers = 0
        private var automatic = ArchiveAutomaticRestoreState()
        private var automaticTicket: UUID?
        private var peer: DocumentRelayArchivePeer?
        private var available = false
        private var peerAccess: DeletedArchivePeerAccess = .blocked
        private var localReadGeneration: UInt64 = 0
        private var localReadCancellation: Atomic<Bool>?
        private var localPagination = DeletedArchiveLocalPagination()
        private var localReadPending = false
        private var status = "blocked"
        private var localRecords: [MessageSavingRecord] = []
        private var localFailed = false
        private var localRevision = ArchiveLocalRevisionState()
        private var localResumeCursor: Int64?
        private var localSnapshot: Int64?
        private var localDatabaseId: String?
        private var request: DocumentCancellation?
        private var requestId: UUID?
        private var pagination: Pagination
        private var run = RunControl()
        private var scanned = 0
        private var found = 0
        private var pageFound = 0
        private var backgroundCompletion: ((Bool) -> Void)?

        init(context: any AccountContextProtocol, peerId: PeerId, offset: Int?, source: Data?, preview: Snapshot?, generation: UInt64, backgroundCompletion: ((Bool) -> Void)? = nil) {
            self.context = context
            self.peerId = peerId
            self.backgroundCompletion = backgroundCompletion
            self.archive = AppActions.perform(.archiveLockSession, context)
            self.cacheGeneration = generation
            self.pagination = preview?.pagination ?? Pagination(offset: offset ?? 0)
            self.source = source
            self.scanned = preview?.scanned ?? (offset ?? 0)
            self.found = preview?.found ?? 0
            self.mediaQueue = DeletedArchiveRelayMediaQueue(account: context.account, peerId: peerId)
            observeAccess()
        }

        private func observeAccess() {
            let visibility = HiddenChatsContext.context(for: context.account).visibility
            let locked = context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged
            let activeAccount = context.sharedContext.activeAccounts
            |> map { $0.primary?.id }
            |> distinctUntilChanged
            let peerView = context.account.postbox.peerView(id: peerId)
            let localChanges = LocalDeletedMessagesJournal.shared.changes(account: context.peerId.toInt64(), peer: peerId.toInt64())
            let access = combineLatest(visibility, locked, activeAccount, peerView, FastSettings.showDeletedMessagesChanged, localChanges)
            let archive = self.archive
            let archiveChanges: Signal<ArchiveLockSession.State?, NoError> = archive.map { $0.changes |> map(Optional.some) } ?? .single(nil)
            let frozen = BookmarkAccessScope.frozenStatus(context: context)
            |> deliverOnMainQueue
            accessDisposable.set((combineLatest(access, archiveChanges, frozen) |> deliverOnMainQueue).start(next: { [weak self] values, archiveState, frozen in
                guard let self else { return }
                let (visibility, locked, activeAccount, view, enabled, revision) = values
                let peer = view.peers[peerId]
                let archiveStatus = archiveState?.status(context.account.id)
                let allowed = enabled && !locked && !frozen && activeAccount == context.account.id && visibility.isVisible(peerId)
                    && (archiveStatus == .disabled || archiveStatus == .unlocked)
                    && DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive)
                let nextAccess = DeletedArchivePeerAccess.resolve(permitted: allowed, peerExists: peer != nil,
                    restricted: peer?.restrictionText(context.contentSettings) != nil)
                guard nextAccess != .blocked else {
                    clear()
                    return
                }
                if peerAccess != nextAccess { clear() }
                var wasBlocked = !available
                available = true
                peerAccess = nextAccess
                let relayPeer = peer.flatMap { DeletedArchiveLoomLibrary.archivePeer(peer: $0, cachedData: view.cachedData, accountPeerId: self.context.peerId, contentSettings: self.context.contentSettings) }
                if self.peer != nil && self.peer != relayPeer {
                    clear()
                    available = true
                    peerAccess = nextAccess
                    wasBlocked = true
                }
                self.peer = relayPeer
                if nextAccess == .localOnly || relayPeer == nil { finishBackground(false) }
                if wasBlocked && nextAccess.canRestore { _ = validateSource() }
                if localRevision.shouldRestore(revision: revision, accessChanged: wasBlocked) {
                    if nextAccess == .localOnly {
                        loadLocalOnly()
                    } else { switch LocalDeletedMessagesJournal.shared.records(account: context.peerId.toInt64(), peer: peerId.toInt64()) {
                    case let .success(records):
                        localRecords = records
                        localFailed = false
                        restoreLocal()
                    case .failure:
                        localFailed = true
                    } }
                }
                if wasBlocked {
                    publish(status: nextAccess == .localOnly || pagination.hasLoaded ? "loaded" : "idle")
                } else {
                    publish(status: status)
                }
                scheduleAutomatic()
            }))
        }

        func attachAutomatic() {
            guard automatic.attach() else { return }
            if available {
                restoreLocal()
                scheduleAutomatic()
            }
        }

        func detachAutomatic() {
            guard automatic.detach() else { return }
            if automatic.shouldCancelRunOnDetach {
                cancel()
            }
            releaseIfIdle()
        }

        private func scheduleAutomatic() {
            guard automatic.owners > 0, automatic.needsScan, automaticTicket == nil,
                  available, peer != nil, !run.running,
                  DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) else { return }
            let accountId = context.peerId.id._internalGetInt64Value()
            guard (try? RelayArchiveKeychain.configuration(recordID: context.account.id.int64, userID: accountId)) != nil else { return }
            let ticket = UUID()
            automaticTicket = ticket
            DeletedArchiveLoomLibrary.automaticScheduler.enqueue(ticket) { [weak self] in
                guard let self, self.automaticTicket == ticket else {
                    DeletedArchiveLoomLibrary.automaticScheduler.finish(ticket)
                    return
                }
                guard self.automatic.owners > 0, self.available, self.peer != nil,
                      DeletedArchiveLoomLibrary.canUseArchive(context: self.context, peerId: self.peerId, archive: self.archive) else {
                    self.finishAutomatic()
                    return
                }
                self.automatic.started(resuming: self.pagination.hasLoaded && self.pagination.nextOffset != nil)
                self.startRemote()
            }
        }

        private func finishAutomatic() {
            guard let ticket = automaticTicket else { return }
            automaticTicket = nil
            DeletedArchiveLoomLibrary.automaticScheduler.finish(ticket)
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            observers += 1
            if run.running { automatic.screenObservesRun() }
            if available {
                if !DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) {
                    clear()
                } else if peerAccess.canRestore && !validateSource() {
                    publish(status: "idle")
                }
            }
            let disposable = state.get().start(next: update)
            return { [weak self] in
                disposable.dispose()
                guard let self else { return }
                self.observers -= 1
                self.releaseIfIdle()
            }
        }

        private func releaseIfIdle() {
            if automatic.owners == 0, automaticTicket == nil,
               localImportControl.mayRelease(observers: observers, remoteRunning: run.running) { onIdle?() }
        }

        private func validateSource() -> Bool {
            guard let source else { return true }
            let accountId = context.peerId.id._internalGetInt64Value()
            let configuration = try? RelayArchiveKeychain.configuration(recordID: context.account.id.int64, userID: accountId)
            let identity = configuration.map { DeletedArchiveLoomLibrary.sourceIdentity(origin: $0.origin, token: $0.token) }
            guard source == identity else {
                run.cancel()
                automatic.blocked()
                automatic.finished()
                finishAutomatic()
                mediaQueue.cancel()
                stopRequest()
                resetPagination()
                self.source = identity
                return false
            }
            return true
        }

        private func loadLocalOnly() {
            localReadGeneration &+= 1
            _ = localReadCancellation?.swap(true)
            localReadPending = false
            localPagination = DeletedArchiveLocalPagination()
            localRecords = []
            localFailed = false
            loadNextLocalPage()
        }

        func loadNextLocalPage() {
            guard peerAccess == .localOnly, localPagination.hasMore, !localReadPending,
                  DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: archive) else { return }
            localReadGeneration &+= 1
            let generation = localReadGeneration
            let cancelled = Atomic(value: false)
            localReadCancellation = cancelled
            localReadPending = true
            let account = context.peerId.toInt64()
            let peer = peerId.toInt64()
            let cursor = localPagination.cursor
            let through = localPagination.through
            publish(status: status)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard !cancelled.with({ $0 }) else { return }
                let result = LocalDeletedMessagesJournal.shared.displayPage(account: account, peer: peer, after: cursor, through: through)
                guard !cancelled.with({ $0 }) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.localReadGeneration == generation, self.peerAccess == .localOnly,
                          DeletedArchiveLoomLibrary.canUseArchive(context: self.context, peerId: self.peerId, archive: self.archive) else { return }
                    self.localReadCancellation = nil
                    self.localReadPending = false
                    switch result {
                    case let .success(page) where self.localPagination.append(page):
                        self.localFailed = false
                        self.localRecords = self.localPagination.records
                    case .success, .failure:
                        self.localFailed = true
                    }
                    self.publish(status: self.status)
                }
            }
        }

        private func restoreLocal() {
            guard peerAccess.canRestore else { return }
            guard localImportControl.request() else { return }
            let generation = localImportControl.generation
            let context = self.context
            let visibility = HiddenChatsContext.context(for: context.account)
            let peerId = self.peerId
            let archive = self.archive
            let signal = LocalDeletedArchiveHistoryImport.restoreJournal(into: context.account,
                recordId: context.account.id, accountPeerId: context.peerId, peerId: peerId, after: localResumeCursor, through: localSnapshot, databaseId: localDatabaseId, isAllowed: {
                    guard FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal,
                          !context.isSupport, !context.sharedContext.lockState.isLocked,
                          let current = visibility.currentIfLoaded else { return false }
                    return current.isVisible(peerId) && archive.map { BookmarkArchiveAccess.allows($0.state, accountId: context.account.id) } == true
                })
            localHistoryImport.set((signal |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self, self.localImportControl.generation == generation else { return }
                let retryPending: Bool
                switch result {
                case .complete:
                    self.localResumeCursor = nil
                    self.localSnapshot = nil
                    self.localDatabaseId = nil
                    retryPending = true
                case let .unavailable(cursor, through, databaseId):
                    self.localResumeCursor = cursor
                    self.localSnapshot = through
                    self.localDatabaseId = databaseId
                    self.localFailed = true
                    retryPending = true
                case .blocked:
                    retryPending = false
                }
                if self.localImportControl.finish(retryPending: retryPending) {
                    self.restoreLocal()
                }
                self.publish(status: self.status)
            }))
        }

        func retryLocal() {
            LocalDeletedMessagesJournal.shared.retry()
            if peerAccess == .localOnly { loadLocalOnly() }
        }

        func load() {
            if peerAccess == .localOnly {
                loadNextLocalPage()
                return
            }
            automatic.manualTakeover()
            if !run.running { finishAutomatic() }
            startRemote()
        }

        private func startRemote() {
            if pagination.nextOffset == nil { resetPagination() }
            guard requestId == nil, pagination.nextOffset != nil, run.start() else {
                if !run.running { finishAutomatic() }
                return
            }
            if observers > 0 { automatic.screenObservesRun() }
            found = 0
            pageFound = 0
            loadPage()
        }

        private func loadPage() {
            guard run.running, requestId == nil else { return }
            guard let peer else {
                run.cancel()
                automatic.finished()
                finishAutomatic()
                return
            }
            guard DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) else {
                clear()
                return
            }
            let accountPeerId = context.peerId
            let accountId = accountPeerId.id._internalGetInt64Value()
            let recordId = context.account.id
            let configuration: RelayArchiveConfiguration
            do {
                guard let stored = try RelayArchiveKeychain.configuration(recordID: recordId.int64, userID: accountId) else {
                    run.cancel()
                    automatic.finished()
                    finishAutomatic()
                    mediaQueue.cancel()
                    resetPagination()
                    publish(status: "setup")
                    return
                }
                configuration = stored
            } catch {
                run.cancel()
                automatic.finished()
                finishAutomatic()
                mediaQueue.cancel()
                resetPagination()
                publish(status: "setup")
                return
            }

            let source = DeletedArchiveLoomLibrary.sourceIdentity(origin: configuration.origin, token: configuration.token)
            if pagination.reconcileSource(previous: self.source, current: source) {
                scanned = 0
                found = 0
                pageFound = 0
                self.source = source
            }

            guard let offset = pagination.nextOffset else {
                run.cancel()
                automatic.finished()
                finishAutomatic()
                return
            }

            let id = UUID()
            requestId = id
            publish(status: "loading")
            let client = DeletedArchiveRelayClient(origin: configuration.origin)
            request = client.fetchPage(token: configuration.token, accountId: accountId, peer: peer, limit: 32, offset: offset, useKeyset: pagination.usesKeyset ?? true, cursor: pagination.nextCursor, allowShortPages: true) { [weak self] result in
                guard let self, requestId == id, let request else { return }
                guard self.peer != nil, DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) else {
                    clear()
                    return
                }
                if case let .success(page) = result {
                    let current = try? RelayArchiveKeychain.configuration(recordID: recordId.int64, userID: accountId)
                    guard current?.origin == configuration.origin, current?.token == configuration.token else {
                        run.cancel()
                        automatic.finished()
                        finishAutomatic()
                        stopRequest()
                        mediaQueue.cancel()
                        resetPagination()
                        publish(status: "setup")
                        return
                    }
                    restore(page, request: request, requestId: id, recordId: recordId, accountPeerId: accountPeerId,
                            client: client, configuration: configuration, relayPeer: peer)
                    return
                }

                stopRequest()
                switch result {
                case .success:
                    break
                case .failure(.unauthorized):
                    run.cancel()
                    automatic.finished()
                    finishAutomatic()
                    mediaQueue.cancel()
                    resetPagination()
                    publish(status: "unauthorized")
                case .failure(.serverStatus(403)):
                    run.cancel()
                    automatic.finished()
                    finishAutomatic()
                    mediaQueue.cancel()
                    resetPagination()
                    publish(status: "forbidden")
                case .failure(.invalidConfiguration):
                    run.cancel()
                    automatic.finished()
                    finishAutomatic()
                    mediaQueue.cancel()
                    resetPagination()
                    publish(status: "setup")
                case .failure(.serverStatus(413)):
                    run.cancel()
                    automatic.finished()
                    finishAutomatic()
                    publish(status: "oversized")
                case .failure(.serverStatus(409)):
                    run.cancel()
                    automatic.finished()
                    finishAutomatic()
                    mediaQueue.cancel()
                    resetPagination()
                    publish(status: "failed")
                case .failure:
                    if run.retry() {
                        DispatchQueue.main.async { [weak self] in self?.loadPage() }
                    } else {
                        run.cancel()
                        automatic.finished()
                        finishAutomatic()
                        publish(status: "failed")
                    }
                }
            }
        }

        private func restore(_ page: DocumentRelayArchivePage, request: DocumentCancellation, requestId: UUID,
                             recordId: AccountRecordId, accountPeerId: PeerId, client: DeletedArchiveRelayClient,
                             configuration: RelayArchiveConfiguration, relayPeer: DocumentRelayArchivePeer) {
            let context = self.context
            let visibility = HiddenChatsContext.context(for: context.account)
            let peerId = self.peerId
            let archive = self.archive
            let importSignal = DeletedArchiveHistoryImport.restoreFoundCount(page, into: context.account, recordId: recordId, accountPeerId: accountPeerId,
                peerId: peerId, contentSettings: context.contentSettings, isAllowed: {
                    guard !request.isCancelled, let current = visibility.currentIfLoaded, current.isVisible(peerId) else { return false }
                    return DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: archive)
                })
            historyImport.set((importSignal |> deliverOnMainQueue).start(next: { [weak self] restoredCount in
                guard let self, self.requestId == requestId else { return }
                guard let restoredCount, peer != nil, DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) else {
                    clear()
                    return
                }
                pageFound = max(pageFound, restoredCount)
                mediaQueue.enqueue(page, client: client, token: configuration.token, relayPeer: relayPeer,
                                   contentSettings: context.contentSettings, authorize: { [weak self] in
                    guard let self, self.peer == relayPeer, context.account.id == recordId, context.peerId == accountPeerId,
                          DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) else { return false }
                    let current = try? RelayArchiveKeychain.configuration(recordID: recordId.int64,
                        userID: accountPeerId.id._internalGetInt64Value())
                    return current?.origin == configuration.origin && current?.token == configuration.token
                }, isAllowed: { [context] in
                    return DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: archive)
                }, completion: { [weak self] success in
                    guard let self, self.requestId == requestId, self.run.running else { return }
                    guard DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId, archive: self.archive) else {
                        self.clear()
                        return
                    }
                    self.stopRequest()
                    guard success else {
                        if self.run.retry() {
                            DispatchQueue.main.async { [weak self] in self?.loadPage() }
                        } else {
                            self.automatic.finished()
                            self.finishAutomatic()
                            self.publish(status: "failed")
                        }
                        return
                    }
                    self.pagination.append(page)
                    self.scanned = page.nextOffset
                    self.found += self.pageFound
                    self.pageFound = 0
                    if self.run.accepted(hasMore: self.pagination.nextOffset != nil) {
                        self.publish(status: "loading")
                        DispatchQueue.main.async { [weak self] in self?.loadPage() }
                    } else {
                        let rescan = self.automatic.completed()
                        self.finishAutomatic()
                        self.publish(status: "loaded")
                        if !rescan { self.finishBackground(true) }
                        if rescan { self.scheduleAutomatic() }
                    }
                })
            }))
        }

        private func finishBackground(_ success: Bool) {
            let completion = backgroundCompletion
            backgroundCompletion = nil
            completion?(success)
        }

        func attachBackground() {
            if backgroundCompletion != nil { attachAutomatic() }
        }

        func cancelBackground() {
            backgroundCompletion = nil
            detachAutomatic()
        }

        func cancel() {
            let wasRunning = run.running
            run.cancel()
            automatic.cancelled()
            finishAutomatic()
            mediaQueue.cancel()
            guard wasRunning || requestId != nil else { return }
            stopRequest()
            publish(status: pagination.hasLoaded ? "loaded" : "idle")
        }

        private func stopRequest() {
            requestId = nil
            request?.cancel()
            request = nil
            historyImport.set(nil)
        }

        private func clear() {
            run.cancel()
            automatic.blocked()
            automatic.finished()
            finishAutomatic()
            peer = nil
            available = false
            peerAccess = .blocked
            localReadGeneration &+= 1
            _ = localReadCancellation?.swap(true)
            localReadCancellation = nil
            localReadPending = false
            localPagination = DeletedArchiveLocalPagination()
            localRecords = []
            localFailed = false
            localRevision.reset()
            localResumeCursor = nil
            localSnapshot = nil
            localDatabaseId = nil
            localImportControl.cancel()
            localHistoryImport.set(nil)
            mediaQueue.cancel()
            stopRequest()
            resetPagination()
            publish(status: "blocked")
        }

        private func resetPagination() {
            pagination.reset()
            scanned = 0
            found = 0
            pageFound = 0
        }

        private func publish(status: String) {
            self.status = status
            if ["blocked", "failed", "oversized", "setup", "unauthorized", "forbidden"].contains(status) { finishBackground(false) }
            var localIds = Set<MessageId>()
            let localRows: [Value] = localRecords.compactMap { record in
                let id = MessageId(peerId: peerId, namespace: record.namespace, id: record.messageId)
                guard localIds.insert(id).inserted else { return nil }
                return .record([
                    "id": .string("\(record.namespace):\(record.messageId)"),
                    "date": .string(DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(record.date)))),
                    "text": .string(record.text),
                ])
            }
            let remoteRows: [Value] = pagination.messages.filter { !localIds.contains(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: $0.messageId)) }.map { message in
                .record([
                    "id": .string("\(Namespaces.Message.Cloud):\(message.messageId)"),
                    "date": .string(DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.date)))),
                    "text": .string(message.text.isEmpty && message.media != nil ? L.voiceOver.chatFile : message.text),
                ])
            }
            state.set(.record(["status": .string(status), "localFailed": .bool(localFailed), "metadataIncomplete": .bool(pagination.hasIncompleteMetadata), "unsupportedMedia": .bool(pagination.hasUnsupportedMedia), "rows": .list(localRows + remoteRows), "more": .bool(pagination.hasMore), "remote": .bool(peer != nil), "localMore": .bool(peerAccess == .localOnly && localPagination.hasMore), "localLoading": .bool(localReadPending), "scanned": .string(String(scanned)), "found": .string(String(found))]))
            releaseIfIdle()
        }

        deinit {
            _ = localReadCancellation?.swap(true)
            accessDisposable.dispose()
            historyImport.dispose()
            localHistoryImport.dispose()
            request?.cancel()
            mediaQueue.cancel()
        }
    }
}
