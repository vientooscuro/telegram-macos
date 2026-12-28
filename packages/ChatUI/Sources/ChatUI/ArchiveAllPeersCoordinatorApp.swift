import DocumentXPC
import Foundation
import HiddenChats
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore

public func beginArchiveAllPeers(context: any AccountContextProtocol) -> Disposable {
    precondition(Thread.isMainThread)
    if !context.isFrozen, !context.isExternal, !context.isSupport {
        let accountPeerId = context.peerId
        _ = context.account.postbox.transaction { transaction -> Int in
            guard (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId else { return 0 }
            return Set(transaction.chatListGetAllPeerIds()).reduce(into: 0) { removed, peerId in
                guard let index = transaction.getPeerChatListIndex(peerId)?.1.messageIndex,
                      DeletedArchiveHistoryImport.isScheduledTimestamp(index.timestamp) else { return }
                removed += DeletedArchiveHistoryImport.removeInvalidRestoredMessages(in: transaction, peerId: peerId)
            }
        }.startStandalone(next: { removed in
            if removed > 0 {
                Logger.shared.log("DeletedArchive", "Removed \(removed) invalid restored messages from local history")
            }
        })
    }
    let lifecycle = ArchiveAllPeersLifecycle(context: context)
    lifecycle.start()
    return ActionDisposable { lifecycle.stop() }
}

private final class ArchiveAllPeersLifecycle {
    private let context: any AccountContextProtocol
    private let lockObserver = MetaDisposable()
    private var timer: Foundation.Timer?
    private var loader: ArchiveAllPeersLoadCancellation?
    private var coordinator: ArchiveAllPeersCoordinator?
    private var queue: ArchiveAllPeersQueue?
    private var source: Data?
    private var epoch: UInt64 = 0
    private var stopped = false
    private var lastCompletion: Date?

    init(context: any AccountContextProtocol) { self.context = context }

    func start() {
        let locked = context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged
        let active = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
        let archive = AppActions.perform(.archiveLockSession, context)
        let archiveChanges: Signal<ArchiveLockSession.State?, NoError> = archive.map { $0.changes |> map(Optional.some) } ?? .single(nil)
        let frozen = BookmarkAccessScope.frozenStatus(context: context)
        lockObserver.set((combineLatest(locked, active, FastSettings.showDeletedMessagesChanged, archiveChanges, frozen) |> deliverOnMainQueue).start(next: { [weak self] _, _, _, _, _ in
            self?.refresh()
        }))
        timer = Foundation.Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private func currentConfiguration() -> RelayArchiveConfiguration? {
        let user = context.peerId.id._internalGetInt64Value()
        return try? RelayArchiveKeychain.configuration(recordID: context.account.id.int64, userID: user)
    }

    private func allowed(_ identity: Data) -> Bool {
        guard !stopped, FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal, !context.isSupport,
              !context.sharedContext.lockState.isLocked,
              let archive = AppActions.perform(.archiveLockSession, context),
              BookmarkArchiveAccess.allows(archive.state, accountId: context.account.id),
              let config = currentConfiguration() else { return false }
        return DeletedArchiveLoomLibrary.sourceIdentity(origin: config.origin, token: config.token) == identity
    }

    private func reset() {
        epoch &+= 1
        loader?.cancel(); loader = nil
        coordinator?.stop(); coordinator = nil
        queue = nil; source = nil; lastCompletion = nil
    }

    func stop() {
        if !Thread.isMainThread { DispatchQueue.main.async { [self] in stop() }; return }
        stopped = true
        timer?.invalidate(); timer = nil
        lockObserver.dispose()
        reset()
    }

    private func refresh() {
        guard !stopped else { return }
        guard let config = currentConfiguration() else { reset(); return }
        let identity = DeletedArchiveLoomLibrary.sourceIdentity(origin: config.origin, token: config.token)
        guard allowed(identity) else { reset(); return }
        if source != identity {
            reset()
            source = identity
            let profile = (Bundle.main.bundleIdentifier ?? "telegram") + ":" + (ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"] ?? "")
            let scope = ArchiveAllPeersScope(profile: profile, accountRecord: context.account.id.int64,
                                             user: context.peerId.id._internalGetInt64Value(), sourceIdentity: identity)
            guard let storage = try? ArchiveAllPeersFileStorage(basePath: URL(fileURLWithPath: context.account.basePath, isDirectory: true), scope: scope) else { reset(); return }
            let captured = epoch
            loader = ArchiveAllPeersLoader.load(scope: scope, storage: storage) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.epoch == captured, self.allowed(identity) else { return }
                    self.loader = nil
                    switch result {
                    case let .success(queue):
                        self.queue = queue
                        self.install(queue: queue, spool: ArchiveAllPeersSpoolClient(storage: storage), configuration: config, identity: identity)
                    case .failure: self.reset()
                    }
                }
            }
            return
        }
        guard let queue, let coordinator else { return }
        guard queue.isValid else { reset(); return }
        if queue.isComplete, let lastCompletion {
            guard Date().timeIntervalSince(lastCompletion) >= 300 else { return }
            self.lastCompletion = nil
            coordinator.restartCompleted()
            return
        }
        coordinator.start()
    }

    private func install(queue: ArchiveAllPeersQueue, spool: ArchiveAllPeersSpoolClient, configuration: RelayArchiveConfiguration, identity: Data) {
        let user = context.peerId.id._internalGetInt64Value()
        let peers = ArchivePeersRelayClient(origin: configuration.origin)
        let retry = ArchivePeerRetryRelayClient(origin: configuration.origin)
        let coordinator = ArchiveAllPeersCoordinator(queue: queue, spool: spool, authorized: { [weak self] in self?.allowed(identity) == true }, fetch: { cursor, pending, limit, capacity, completion in
            let known = pending.map { DocumentRelayArchivePeerRetryToken(token: $0, accountId: user) }
            let options = DocumentRelayArchivePeersDeferredOptions(capacity: capacity, knownRetry: known)
            let token = cursor.map { DocumentRelayArchivePeersCursor(token: $0, accountId: user) }
            let request = peers.fetchPage(token: configuration.token, accountId: user, limit: limit, cursor: token, deferred: options) { result in
                switch result {
                case let .success(page): completion(.page(peerIds: page.peerIds, deferred: page.deferredPeerTokens, nextCursor: page.nextCursor))
                case .failure(.restartScan), .failure(.restartScanRetainingRetry): completion(.restart)
                case .failure: completion(.unavailable)
                }
            }
            return { request.cancel() }
        }, retry: { token, completion in
            let request = retry.retry(token: configuration.token, accountId: user, retry: .init(token: token, accountId: user)) { result in
                switch result {
                case let .success(.available(peer)): completion(.available(peer))
                case .success(.denied): completion(.denied)
                case .failure(.restartScan), .failure(.restartScanRetainingRetry): completion(.restart)
                case .failure: completion(.unavailable)
                }
            }
            return { request.cancel() }
        }, restore: { [context] marked, completion in
            guard let peer = Self.peerId(marked) else { completion(false); return {} }
            let disposable = DeletedArchiveLoomLibrary.beginBackgroundRestore(context: context, peerId: peer, completion: completion)
            return { disposable.dispose() }
        }, finished: { [weak self] in self?.lastCompletion = Date() })
        self.coordinator = coordinator
        refresh()
    }

    private static func peerId(_ marked: Int64) -> PeerId? {
        let marker: Int64 = 1_000_000_000_000
        if marked > 0 { return PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(marked)) }
        guard marked != 0 && marked != Int64.min else { return nil }
        if marked > -marker { return PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(-marked)) }
        let id = -marked - marker
        guard id > 0 else { return nil }
        return PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(id))
    }
}

private final class ArchiveAllPeersSpoolClient: ArchiveAllPeersSpoolOperations {
    private let spool: ArchiveAllPeersSpool
    init(storage: ArchiveAllPeersFileStorage) { spool = ArchiveAllPeersSpool(storage: storage) }
    func enqueue(_ peers: [Int64]) throws { try spool.enqueue(peers) }
    func deferPeer(_ peer: Int64) throws { try spool.deferPeer(peer) }
    func remove(_ peer: Int64) throws { try spool.remove(peer) }
    func rearm() throws -> Bool { try spool.rearm() }
    func next(_ completion: @escaping (ArchiveAllPeersCoordinator.SpoolResult) -> Void) -> ArchiveAllPeersCoordinator.Cancel {
        let cancellation = ArchiveAllPeersLoadCancellation()
        DispatchQueue.global(qos: .utility).async { [spool] in
            do {
                let names = try spool.readyNames(limit: 1)
                guard !cancellation.isCancelled else { return }
                if names.isEmpty {
                    let result: ArchiveAllPeersCoordinator.SpoolResult = try spool.hasDelayed() ? .waiting : .empty
                    DispatchQueue.main.async { if !cancellation.isCancelled { completion(result) } }
                    return
                }
                let data = try JSONEncoder().encode(names)
                let request = DocumentClient.fast.parseArchivePeersSpool(data: data) { peers in
                    DispatchQueue.main.async {
                        guard !cancellation.isCancelled else { return }
                        if let peers, peers.count == 1 { completion(.peer(peers[0])) }
                        else { completion(.unavailable) }
                    }
                }
                cancellation.install(request)
            } catch {
                DispatchQueue.main.async { if !cancellation.isCancelled { completion(.unavailable) } }
            }
        }
        return { cancellation.cancel() }
    }
}
